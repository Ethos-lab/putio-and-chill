import AMDBCore
import AMDBKit
import SwiftUI

struct EpisodeList: View {
    let model: TitleModel
    /// The open iPhone Duo's episode pane: the seasons as chips (the season's buttons beside them when they fit, under
    /// them when not) and an "Episodes" heading, instead of the season menu.
    var seasonChips = false
    @Environment(AppModel.self) private var app
    @Environment(OfflineDownloader.self) private var downloader
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.narrowPane) private var narrowPane
    @State private var confirmRemove = false

    var body: some View {
        let seasons = model.detail?.seasons ?? []
        VStack(alignment: .leading, spacing: 16) {
            if seasonChips {
                chipsHeader(seasons)
            } else if sizeClass == .compact {
                // iPhone: the season name on its own line, the buttons under it (they'd wrap beside it).
                VStack(alignment: .leading, spacing: 12) {
                    seasonMenu(seasons)
                    // Both buttons are put.io's (its downloads, Get for the season).
                    if app.putio != nil, let season = model.selectedSeason {
                        HStack(spacing: 10) {
                            downloadSeasonButton(season)
                            seasonButton(season)
                        }
                        .lineLimit(1)
                    }
                }
            } else {
                HStack {
                    seasonMenu(seasons)
                    Spacer()
                    if app.putio != nil, let season = model.selectedSeason {
                        downloadSeasonButton(season)
                        seasonButton(season)
                    }
                }
                .lineLimit(1)
            }
            if !app.isSignedIn { SignInToPlayNote() }
            onDeviceRow
            ForEach(model.episodes) { episode in
                if let season = model.selectedSeason {
                    EpisodeRow(model: model, season: season, episode: episode, next: nextEpisode(after: episode.number, in: season))
                        .id(EpisodeKey(tmdbID: model.item.tmdbID, season: season, episode: episode.number))
                }
            }
        }
        .padding(.horizontal, Metrics.gutter(sizeClass))
        // Opened before the library knew where you are: move to the season being watched once it's known.
        .task(id: "\(model.watchingSeason ?? 0)-\(model.detail != nil)") { await model.followWatchingSeason() }
    }

    private func chipsHeader(_ seasons: [SeasonSummary]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    chips(seasons)
                    Spacer(minLength: 8)
                    seasonButtons
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 12) {
                    // Many seasons: the chips scroll sideways.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) { chips(seasons) }.lineLimit(1)
                    }
                    // Download and Get side by side when they fit the pane, else one under the other, where their
                    // labels may wrap (the largest text sizes).
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { seasonButtons }.lineLimit(1)
                        VStack(alignment: .leading, spacing: 10) { seasonButtons }
                    }
                }
            }
            Text("Episodes").font(.headline)
        }
    }

    /// Download and Get for the selected season (both put.io's).
    @ViewBuilder private var seasonButtons: some View {
        if app.putio != nil, let season = model.selectedSeason {
            downloadSeasonButton(season)
            seasonButton(season)
        }
    }

    private func chips(_ seasons: [SeasonSummary]) -> some View {
        ForEach(seasons, id: \.number) { season in
            let selected = season.number == model.selectedSeason
            Button { Task { await model.selectSeason(season.number) } } label: {
                HStack(spacing: 5) {
                    Text(season.name)
                    if let mark = model.seasonMark(season.number) { DownloadMark(status: DownloadMark.Status(mark).iconOnly, size: 12) }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(selected ? Color.black : .white.opacity(0.75))
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.1)), in: Capsule())
                // A 44 pt touch target around the 32 pt chip.
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.lift)
            .accessibilityAddTraits(selected ? .isSelected : [])
            // Long-press (right-click on the Mac): Mark Season as Watched / Unwatched.
            .contextMenu { MarkWatchedItems(season: season.number, of: model, app: app) }
        }
    }

    private func seasonMenu(_ seasons: [SeasonSummary]) -> some View {
        Menu {
            ForEach(seasons, id: \.number) { season in
                Button { Task { await model.selectSeason(season.number) } } label: {
                    switch model.seasonMark(season.number) {
                    case .inPutio?: Label("\(season.name) · In put.io", systemImage: "checkmark.circle.fill")
                    case let .downloading(text)?: Label([season.name, text ?? "Downloading"].joined(separator: " · "), systemImage: "clock.fill")
                    case nil: Text(season.name)
                    }
                }
            }
            // The season shown: Mark Season as Watched / Unwatched.
            if let season = model.selectedSeason, !app.isGuest {
                Section { MarkWatchedItems(season: season, of: model, app: app) }
            }
        } label: {
            HStack(spacing: 6) {
                Text(seasons.first { $0.number == model.selectedSeason }?.name ?? "Season").font(.title3.weight(.semibold))
                if let season = model.selectedSeason, let mark = model.seasonMark(season) {
                    DownloadMark(status: .init(mark), size: 15)
                }
                Image(systemName: "chevron.down").font(.caption.bold())
            }
            .foregroundStyle(.white)
        }
    }

    /// Every episode of this show saved on this device (any season), finished or still downloading.
    private var showDownloads: [DownloadRecord] {
        let tmdbID = model.item.tmdbID
        let libraryIDs = Set(app.library.matching(tmdbID: tmdbID).map(\.id))
        return app.downloads.records.filter { record in
            (record.tmdbID == tmdbID && record.kind == .tv) || libraryIDs.contains(record.fileID)
        }
    }

    /// "8 episodes on this device · 12.4 GB" with Remove Downloads, for the whole show.
    @ViewBuilder private var onDeviceRow: some View {
        let records = showDownloads
        let finished = records.filter { if case .done = $0.state { true } else { false } }
        // "N downloading": only what's on its way (not failed or removed ones).
        let onDevice = finished.count + records.filter(\.state.isActive).count
        if !records.isEmpty {
            Group {
                if narrowPane {
                    // The open iPhone Duo's narrow pane at large text sizes: Remove under the summary rather than
                    // squeezing it to a column of letters.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { onDeviceSummaryLabel(finished: finished.count, total: onDevice); Spacer(minLength: 8); removeButton }
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) { onDeviceSummaryLabel(finished: finished.count, total: onDevice) }
                            removeButton
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        onDeviceSummaryLabel(finished: finished.count, total: onDevice)
                        Spacer(minLength: 8)
                        removeButton
                    }
                }
            }
            // Everything of the show on this list goes (also downloads that failed or were removed), as the toast says.
            .alert("Remove \(records.count) download\(records.count == 1 ? "" : "s") of \(model.item.title)?",
                   isPresented: $confirmRemove) {
                Button("Cancel", role: .cancel) {}
                Button("Remove from This Device", role: .destructive) {
                    let ids = records.map(\.fileID)
                    Task {
                        for id in ids { await downloader.cancel(fileID: id) }
                        router.toast = "Removed \(ids.count) download\(ids.count == 1 ? "" : "s")"
                    }
                }
            } message: {
                Text("Frees \(Format.bytes(finished.compactMap { downloader.size(fileID: $0.fileID) }.reduce(0, +))) on this device. The episodes stay in your put.io.")
            }
        }
    }

    /// The icon and "8 episodes on this device · 12.4 GB" (two views: they sit straight in the row's HStack).
    @ViewBuilder private func onDeviceSummaryLabel(finished: Int, total: Int) -> some View {
        Image(systemName: "arrow.down.circle.fill").foregroundStyle(.white.opacity(0.6))
        Text(onDeviceSummary(finished: finished, total: total))
            .font(.footnote).foregroundStyle(.white.opacity(0.7))
    }

    private var removeButton: some View {
        Button(role: .destructive) { confirmRemove = true } label: {
            Label(sizeClass == .compact ? "Remove" : "Remove Downloads", systemImage: "trash")
        }
        .buttonStyle(.glassPill)
        .lineLimit(1)
        .fixedSize()
        .accessibilityLabel("Remove all downloads of \(model.item.title) from this device")
    }

    private func onDeviceSummary(finished: Int, total: Int) -> String {
        let bytes = showDownloads.compactMap { downloader.size(fileID: $0.fileID) }.reduce(Int64(0), +)
        var text = "\(finished) episode\(finished == 1 ? "" : "s") on this device"
        if total > finished { text += " · \(total - finished) downloading" }
        if bytes > 0 { text += " · \(Format.bytes(bytes))" }
        return text
    }

    /// Saves every episode of the season that's already in put.io to this device (downloads are put.io's: an episode
    /// that's only on a Jellyfin server doesn't count, and one in both downloads put.io's copy). Says "Season
    /// downloaded" only when every episode of the season is on the device; hidden when put.io has none of them.
    @ViewBuilder private func downloadSeasonButton(_ season: Int) -> some View {
        let inPutio = app.library.putioEpisodes(tmdbID: model.item.tmdbID, season: season, episodes: model.episodes.map(\.number))
        // Each episode by its title key: any copy of it on the device (or on its way) counts, not just put.io's first.
        let states = inPutio.map { app.downloads.shown(for: $0)?.state }
        let downloaded = states.filter { if case .done? = $0 { true } else { false } }.count
        let active = states.filter { $0?.isActive == true }.count
        // Not on the device yet (never downloaded, a download that failed, or one deleted outside the app).
        let missing = zip(inPutio, states).filter { _, state in state?.holdsTitle != true }.map(\.0)
        let status = SeasonDownloadStatus.of(total: model.episodes.count, inPutio: inPutio.count, downloaded: downloaded,
                                             active: active)
        if !inPutio.isEmpty {
            Button {
                Task { for entry in missing { await downloader.start(entry) } }
            } label: {
                switch status {
                case let .download(count, wholeSeason):
                    Label(wholeSeason ? "Download season" : "Download \(count) episode\(count == 1 ? "" : "s")",
                          systemImage: "arrow.down.to.line")
                case let .downloading(count):
                    Label("Downloading \(count)…", systemImage: "arrow.down.circle")
                case .seasonDownloaded:
                    Label("Season downloaded", systemImage: "checkmark.circle.fill")
                case let .partial(done, total):
                    Label("\(done) of \(total) downloaded", systemImage: "checkmark.circle")
                }
            }
            .buttonStyle(.glassPill)
            .disabled(missing.isEmpty || !OfflineDownloader.isSupported)
            .accessibilityHint(OfflineDownloader.isSupported ? "Saves \(missing.count) episodes for offline viewing" : "Downloads need a real device")
        }
    }

    @ViewBuilder private func seasonButton(_ season: Int) -> some View {
        switch model.action(season: season, episode: nil) {
        case let .downloading(transfer):
            DownloadStatus(transfer: transfer)
        default:
            // Every episode is already in put.io: nothing to get (it comes back if one goes missing). Only with Get.
            if app.canGet, !model.isSeasonInPutio(season) {
                getSeasonButton(season)
            }
        }
    }

    private func getSeasonButton(_ season: Int) -> some View {
            Button {
                guard let query = model.query(season: season) else {
                    router.toast = model.queryUnavailableMessage
                    return
                }
                router.versions = VersionsRequest(query: query, target: model.target(season: season), playNow: [])
            } label: { Label("Get season", systemImage: "square.stack.3d.down.right") }
            .buttonStyle(.glassPill)
    }

    private func nextEpisode(after number: Int, in season: Int) -> NextEpisode? {
        guard model.episodes.contains(where: { $0.number == number + 1 }) else { return nil }
        return NextEpisode(query: model.query(season: season, episode: number + 1),
                           target: model.target(season: season, episode: number + 1),
                           label: "S\(season) · E\(number + 1)")
    }
}

private struct EpisodeRow: View {
    let model: TitleModel
    let season: Int
    let episode: Episode
    let next: NextEpisode?
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.narrowPane) private var narrowPane

    var body: some View {
        let regular = sizeClass != .compact
        let library = app.library
        let files = library.matching(tmdbID: model.item.tmdbID, season: season, episode: episode.number)
        let watched = files.max { library.resumeSeconds(for: $0) < library.resumeSeconds(for: $1) }
        let resume = watched.map { library.resumeSeconds(for: $0) } ?? 0
        // Watched to the end (and not started again): a ✓ and a full bar. A position in the credits counts too (put.io's
        // from another device), so it doesn't show "3m left". No file of it left (deleted since): seen if it was.
        let finished = watched.map(library.isWatched) == true || (resume < 30 && files.contains(where: library.isWatched))
            || (files.isEmpty && library.hasWatchedMark(tmdbID: model.item.tmdbID, kind: .tv, season: season, episode: episode.number))
        let estimate = episode.runtimeMinutes.map { $0 * 60 }
        let fraction = watched.flatMap { library.watchedFraction(for: $0, estimatedLength: estimate) }
        let left = watched.flatMap { library.remainingSeconds(for: $0, estimatedLength: estimate) }
        HStack(alignment: .center, spacing: regular ? 14 : 10) {
            // Started episodes: time left on the picture and a bar under it showing how much is watched.
            VStack(spacing: 5) {
                RemoteImage(path: episode.stillPath, size: "w300", seed: "\(model.item.title) \(episode.number)")
                    .frame(width: regular ? 220 : 104, height: regular ? 124 : 58)
                    .overlay(alignment: .bottomLeading) {
                        if finished {
                            WatchedBadge().padding(6)
                        } else if resume >= 30, regular || left != nil {
                            Label(left.map(Format.left) ?? "Resume \(Format.clock(resume))", systemImage: "play.fill")
                                .font(.caption2.weight(.bold)).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.6), in: Capsule()).padding(6)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) { if !regular { downloadBadge } }
                if finished {
                    WatchedBar(fraction: 1, height: regular ? 4 : 3).frame(width: regular ? 220 : 104)
                } else if let fraction {
                    WatchedBar(fraction: fraction, height: regular ? 4 : 3).frame(width: regular ? 220 : 104)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(episode.number). \(episode.name)").font(regular ? .headline : .subheadline.weight(.semibold))
                    .lineLimit(regular ? 1 : 2)
                if narrowPane {
                    // The open iPhone Duo's episode pane is narrower than an iPhone: the runtime, then the IMDb score,
                    // give way before the row would run past the pane.
                    ViewThatFits(in: .horizontal) {
                        meta(regular: regular, score: true, runtime: true)
                        meta(regular: regular, score: true, runtime: false)
                        meta(regular: regular, score: false, runtime: false)
                    }
                } else {
                    meta(regular: regular, score: true, runtime: true)
                }
                if regular, !episode.overview.isEmpty {
                    Text(episode.overview).font(.footnote).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }
            }
            Spacer(minLength: regular ? 8 : 4)
            EpisodeActionButton(model: model, season: season, episode: episode.number, next: next, watched: finished)
        }
        .padding(10)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
    }

    private func meta(regular: Bool, score showsScore: Bool, runtime showsRuntime: Bool) -> some View {
        HStack(spacing: 10) {
            // iPhone: just the clock (the ring beside the row shows how far it is).
            if let mark = putioMark { DownloadMark(status: regular ? mark : mark.iconOnly, size: 12).fixedSize() }
            // The profile's own rating of the episode, before IMDb's score: a small glass capsule like the title
            // page's, so it isn't taken for the best-of-season star.
            if let mine = yourRating {
                Text("\(Image(systemName: "star.fill")) \(mine)")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .glassCapsule()
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Your rating, \(mine) out of 10")
            }
            if showsScore, let score = model.episodeRatings[episode.number] {
                IMDbScore(rating: score.rating).font(.caption.weight(.semibold)).fixedSize()
            }
            if showsRuntime, let runtime = Format.runtime(episode.runtimeMinutes) {
                Text(runtime).font(.caption).foregroundStyle(.white.opacity(0.55)).fixedSize()
            }
            if isBestOfSeason {
                Group {
                    if regular {
                        Label("Best of season", systemImage: "star.fill").font(.caption2.weight(.semibold)).lineLimit(1)
                    } else {
                        Image(systemName: "star.fill").font(.caption2)
                    }
                }
                .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.09))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Best of season")
            }
        }
    }

    /// This profile's rating of the episode (1–10), if it gave one.
    private var yourRating: Int? {
        TitleMarks.key(tmdbID: model.item.tmdbID, kind: .tv, season: season, episode: episode.number).flatMap(app.rating(for:))
    }

    /// Where the episode is with put.io: in it, downloading (its own download or its season's), or failed.
    private var putioMark: DownloadMark.Status? {
        switch model.action(season: season, episode: episode.number) {
        case .play, .resume: .ready
        case let .downloading(transfer): .downloading(transfer.statusText)
        case .failed: .failed
        case .get: nil
        }
    }

    /// On iPhone the Download button lives in the ⋯ menu; its state shows here.
    @ViewBuilder private var downloadBadge: some View {
        let entries = app.library.matching(tmdbID: model.item.tmdbID, season: season, episode: episode.number)
        let states = entries.compactMap { app.downloads.shown(for: $0)?.state }
        if states.contains(where: { if case .done = $0 { true } else { false } }) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(.white, Theme.good)
                .padding(5).accessibilityLabel("Downloaded")
        } else if let progress = states.compactMap({ if case let .downloading(value) = $0 { value } else { nil } }).first {
            ProgressRing(progress: progress, lineWidth: 2.5).frame(width: 16, height: 16).padding(6)
                .background(.black.opacity(0.5), in: Circle()).padding(3).accessibilityLabel("Downloading")
        }
    }

    /// Highest IMDb score in a season with at least three rated episodes.
    private var isBestOfSeason: Bool {
        let scores = model.episodeRatings
        guard scores.count >= 3, let mine = scores[episode.number]?.rating else { return false }
        return scores.values.allSatisfy { $0.rating <= mine } && scores.values.filter { $0.rating == mine }.count == 1
    }
}

private struct NarrowPaneKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// The open iPhone Duo's trailing pane (about 340 pt for content, narrower than an iPhone).
    var narrowPane: Bool {
        get { self[NarrowPaneKey.self] }
        set { self[NarrowPaneKey.self] = newValue }
    }
}
