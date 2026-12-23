import AMDBCore
import AMDBKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Movie Night: guests scan the code, like or pass on movies from this library on their phones, and the first one
/// everybody likes plays. The web page they use is up only while this page is.
struct TVMovieNightView: View {
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @State private var night: MovieNight?
    @State private var isShown = false

    var body: some View {
        Group {
            if let night {
                if night.room.movies.count < 2 {
                    message("Movie Night picks from the movies in your library. Add a few, and come back with friends.")
                } else if let problem = night.problem {
                    message(problem)
                } else {
                    switch night.room.phase {
                    case .lobby: lobby(night)
                    case .voting: voting(night)
                    case let .match(id): match(night, id)
                    case let .results(ids): results(night, ids)
                    case .playing: ProgressView()
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvPageBackground()
        .toolbar(.hidden, for: .tabBar)
        .animation(.easeInOut(duration: 0.3), value: night?.room.phase)
        .task {
            // May run before onAppear.
            isShown = true
            await prepare()
        }
        .onAppear {
            isShown = true
            if let night { Task { await night.open() } }
        }
        // Nobody touches the remote while they vote. Left open and forgotten, the TV may sleep again.
        .task(id: night?.room.phase) {
            UIApplication.shared.isIdleTimerDisabled = true
            try? await Task.sleep(for: .seconds(30 * 60))
            if !Task.isCancelled { UIApplication.shared.isIdleTimerDisabled = false }
        }
        .onDisappear {
            isShown = false
            UIApplication.shared.isIdleTimerDisabled = false
            // Playing: the phones hear about it first.
            if case .playing = night?.room.phase { night?.close(after: .seconds(4)) } else { night?.close() }
        }
        // The system takes the page down with the app; it comes back at the same address.
        .onChange(of: scenePhase) { _, phase in
            guard isShown, let night else { return }
            switch phase {
            case .active: Task { await night.open() }
            case .background: night.close()
            default: break
            }
        }
        // Another profile, or a child's: the movies are chosen again.
        .onChange(of: app.kidsAge()) { prepareAgain() }
        // Opened while the library was still being read.
        .onChange(of: app.library.entries.count) {
            if let night, night.room.movies.count < 2 { prepareAgain() }
        }
        .onChange(of: night?.room.phase) { _, phase in
            if case let .playing(id)? = phase { play(id) }
        }
    }

    private func prepareAgain() {
        night?.close()
        night = nil
        if isShown { Task { await prepare() } }
    }

    private func prepare() async {
        guard night == nil else { return }
        let entries = await app.kidsAllowed(app.library.entries) { TitleRef($0.match) }
        guard night == nil, isShown else { return }
        let seen = app.surpriseSeen()
        let movies = MovieNight.candidates(entries) { entry in
            app.library.isWatched(entry) || entry.match.map { seen.contains("movie-\($0.tmdbID)") } == true
        }
        let catalog = app.catalog
        let new = MovieNight(movies: movies, details: { id in
            guard let detail = try? await catalog?.detail(.movie, id: id) else { return nil }
            return (detail.runtimeMinutes, detail.item.voteAverage)
        })
        night = new
        if movies.count >= 2 { await new.open() }
    }

    /// The copy watched last, else the first one, from the beginning: it's a new evening.
    private func play(_ id: Int) {
        let copies = app.library.copies(tmdbID: id, kind: .movie, season: nil, episode: nil)
        guard let entry = app.library.lastWatchedCopy(copies) ?? copies.first else {
            router.notice = "That movie isn't in your library anymore."
            router.goBack()
            return
        }
        router.goBack()
        router.play(entry, from: 0, exactStart: true)
    }

    // MARK: Pages

    private func message(_ text: String) -> some View {
        VStack(spacing: 40) {
            Text("Movie Night").font(.system(size: 60, weight: .bold))
            Text(text).font(.system(size: 32)).foregroundStyle(TVMetrics.secondaryText)
                .multilineTextAlignment(.center).frame(maxWidth: 1000)
            Button("Back") { router.goBack() }.tvPill()
        }
    }

    private func lobby(_ night: MovieNight) -> some View {
        let people = night.room.guests
        let ready = people.count >= 2
        return HStack(alignment: .center, spacing: 110) {
            VStack(alignment: .leading, spacing: 34) {
                Text("Movie Night").font(.system(size: 76, weight: .bold))
                Text("Everyone scans the code and likes the movies they'd watch. The first one you all like starts here.")
                    .font(.system(size: 32)).foregroundStyle(TVMetrics.secondaryText).fixedSize(horizontal: false, vertical: true)
                Text(people.isEmpty ? "Nobody's here yet." : people.map(\.name).formatted(.list(type: .and)))
                    .font(.system(size: 36, weight: .semibold)).lineLimit(3)
                    .foregroundStyle(people.isEmpty ? TVMetrics.secondaryText : .white)
                    .contentTransition(.opacity)
                // Always there to be focused, so Back works as everywhere.
                Button(ready ? "Start" : people.isEmpty ? "Waiting for People" : "Waiting for One More") { night.start() }
                    .tvPill().padding(.top, 10)
                    .accessibilityIdentifier("movie-night-start")
            }
            .frame(maxWidth: 860, alignment: .leading)
            VStack(spacing: 26) {
                if let link = night.link { QRCode(text: link.absoluteString).frame(width: 440, height: 440) }
                if let address = night.address {
                    Text("Can't scan? Open \(address)\nand type \(Text(night.room.code).bold().foregroundStyle(.white))")
                        .font(.system(size: 28)).monospacedDigit().foregroundStyle(TVMetrics.secondaryText)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("movie-night-address")
                }
                Text("Phones need to be on the same Wi-Fi.").font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
            }
            .frame(width: 620)
        }
        .padding(.horizontal, 80)
    }

    private func voting(_ night: MovieNight) -> some View {
        let total = night.room.movies.count
        return HStack(alignment: .center, spacing: 110) {
            VStack(alignment: .leading, spacing: 40) {
                Text("Vote on your phones").font(.system(size: 60, weight: .bold))
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(night.room.guests) { guest in
                        let done = night.room.movies.count { guest.votes[$0.id] != nil }
                        HStack(spacing: 28) {
                            Text(guest.name).font(.system(size: 30, weight: .semibold)).lineLimit(1).frame(width: 340, alignment: .leading)
                            Capsule().fill(.white.opacity(0.18)).frame(width: 340, height: 10)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.white).frame(width: 340 * Double(done) / Double(max(total, 1)), height: 10)
                                }
                                .animation(.easeOut(duration: 0.3), value: done)
                            Text(done == total ? "Done" : "\(done) of \(total)").font(.system(size: 26)).monospacedDigit()
                                .foregroundStyle(TVMetrics.secondaryText)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                Button("Show the Favorites Now") { night.finish() }.tvPill()
            }
            // For whoever comes late.
            VStack(spacing: 20) {
                if let link = night.link { QRCode(text: link.absoluteString).frame(width: 240, height: 240) }
                Text("Join in").font(.system(size: 26)).foregroundStyle(TVMetrics.secondaryText)
            }
        }
        .padding(.horizontal, 80)
    }

    private func match(_ night: MovieNight, _ id: Int) -> some View {
        let movie = night.room.movie(id)
        let entry = app.library.copies(tmdbID: id, kind: .movie, season: nil, episode: nil).first
        return VStack(alignment: .leading, spacing: 26) {
            Text("It's a match!").font(.system(size: 40, weight: .semibold))
            Text(movie?.title ?? "").font(.system(size: 88, weight: .bold)).lineLimit(2).minimumScaleFactor(0.6)
            Text("Starts in \(night.secondsLeft ?? 0)").font(.system(size: 34)).monospacedDigit().foregroundStyle(TVMetrics.secondaryText)
                .contentTransition(.numericText(countsDown: true))
            HStack(spacing: 24) {
                Button("Play Now") { night.play(id) }.tvPill()
                Button("Not This One") { night.refuseMatch() }.tvPill()
            }
            .padding(.top, 10)
        }
        .padding(90)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .background {
            ZStack {
                RemoteImage(path: entry?.match?.backdropPath, size: "original", seed: movie?.title ?? "")
                LinearGradient(colors: [.black.opacity(0.9), .black.opacity(0.2)], startPoint: .bottomLeading, endPoint: .topTrailing)
            }
            .ignoresSafeArea()
        }
    }

    private func results(_ night: MovieNight, _ ids: [Int]) -> some View {
        VStack(spacing: 50) {
            VStack(spacing: 14) {
                Text(ids.isEmpty ? "Nobody liked anything" : "No match, but close").font(.system(size: 60, weight: .bold))
                Text(ids.isEmpty ? "Tough crowd." : "Pick one of your favorites.").font(.system(size: 32)).foregroundStyle(TVMetrics.secondaryText)
            }
            if !ids.isEmpty {
                HStack(alignment: .top, spacing: 60) {
                    ForEach(ids.compactMap(night.room.movie)) { movie in
                        VStack(spacing: 24) {
                            Button { night.play(movie.id) } label: {
                                RemoteImage(path: movie.poster, size: "w500", seed: movie.title)
                                    .frame(width: 300, height: 450).clipped()
                            }
                            .buttonStyle(.card)
                            .accessibilityLabel("Play \(movie.title)")
                            VStack(spacing: 4) {
                                Text(movie.title).font(.system(size: 28, weight: .semibold)).lineLimit(1)
                                Text("Liked by \(night.room.likes(movie.id)) of \(night.room.guests.count)").font(.system(size: 24))
                                    .foregroundStyle(TVMetrics.secondaryText)
                            }
                            .frame(width: 320)
                        }
                    }
                }
                .focusSection()
            }
            if night.room.hasMore {
                Button("Vote on More Movies") { night.nextRound() }.tvPill()
            } else if ids.isEmpty {
                Button("Back") { router.goBack() }.tvPill()
            }
        }
    }
}

/// A QR code, drawn sharp at any size.
private struct QRCode: View {
    let text: String

    var body: some View {
        Group {
            if let image = Self.image(text) {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
            }
        }
        .padding(24)
        .background(.white, in: RoundedRectangle(cornerRadius: 28))
        .accessibilityElement()
        .accessibilityLabel("QR code for Movie Night")
    }

    private static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
