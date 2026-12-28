import AMDBCore
import AMDBKit
import SwiftUI

/// put.io's OAuth app; its redirect (amdb://oauth/putio) is registered with put.io and can't change.
enum PutioConfig {
    static let clientID = "9877"
    static let redirectURI = "amdb://oauth/putio"
    static let callbackScheme = "amdb"
}

/// First launch: a welcome over drifting posters, then "Where are your movies?" with a card for each kind of library.
/// Any number can be added (or none: just browse). `finish`: on to the app.
struct WelcomeFlow: View {
    let finish: () -> Void
    @State private var showsLibraries = false

    var body: some View {
        ZStack {
            if showsLibraries {
                LibraryPicker(back: { withAnimation(.smooth) { showsLibraries = false } }, finish: finish)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                WelcomeScreen(next: { withAnimation(.smooth) { showsLibraries = true } })
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .background(Color.black)
    }
}

/// The poster wall, the name, one line and Get started. Builds without a bundled TMDB token ask for one here first.
private struct WelcomeScreen: View {
    let next: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tmdbToken = ""
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            PosterWall()
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                ArcanaMark(height: sizeClass == .compact ? 96 : 124, deals: true)
                ArcanaWordmark(height: sizeClass == .compact ? 52 : 66)
                    .foregroundStyle(Brand.cream)
                    .padding(.top, 6)
                Text("Your movies and shows, from everywhere.")
                    .font(sizeClass == .compact ? .title3 : .title2).foregroundStyle(.white.opacity(0.8))
                if needsToken { tokenField }
                Button(action: next) { Text("Get started").frame(maxWidth: .infinity) }
                    .buttonStyle(.primaryPill)
                    .disabled(app.catalog == nil)
                    .opacity(app.catalog == nil ? 0.4 : 1)
                    .padding(.top, 10)
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.bottom, 44)
            .frame(maxWidth: .infinity, alignment: sizeClass == .compact ? .leading : .center)
        }
    }

    private var needsToken: Bool { !app.usesBundledTMDB && app.catalog == nil }

    /// Only builds without a bundled token: the catalog needs one.
    private var tokenField: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This build needs a TMDB token: themoviedb.org → Settings → API → **API Read Access Token**.")
                .font(.footnote).foregroundStyle(.white.opacity(0.7))
            HStack {
                SecureField("eyJhbGciOi…", text: $tmdbToken).textFieldStyle(.roundedBorder)
                Button { Task { await saveTMDB() } } label: { busy ? AnyView(ProgressView()) : AnyView(Text("Verify")) }
                    .buttonStyle(.glassPill)
                    .disabled(tmdbToken.isEmpty || busy)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.poor) }
        }
        .padding(16)
        .glassRounded()
    }

    private func saveTMDB() async {
        busy = true
        defer { busy = false }
        let token = tmdbToken.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await app.validateTMDB(token)
            app.setToken(token, for: .tmdb)
            problem = nil
        } catch {
            problem = "TMDB rejected that token. Copy the long “API Read Access Token”, not the short API key."
        }
    }
}

/// "Where are your movies?": a card per kind of library, each opening the same sign-in as Settings → Media Servers.
private struct LibraryPicker: View {
    let back: () -> Void
    let finish: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var putioName: String?
    @State private var adding: AddSourceSheet?
    @State private var addingFolder = false

    var body: some View {
        let choices = app.libraryChoices(putioName: putioName, includeFolders: true)
        let anyAdded = choices.contains { $0.isAdded }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button(action: back) { Label("Back", systemImage: "chevron.left").font(.body.weight(.semibold)) }
                    .buttonStyle(.plain).foregroundStyle(.white.opacity(0.8))
                VStack(alignment: .leading, spacing: 8) {
                    Text("Where are your movies?")
                        .font(.system(size: sizeClass == .compact ? 34 : 44, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Add as many as you like. You can change them later in Settings → Media Servers.")
                        .font(.callout).foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: sizeClass == .compact ? 2 : 3),
                          spacing: 14) {
                    ForEach(choices) { choice in card(choice) }
                }
                Button(action: finish) {
                    Text(anyAdded ? "Start watching" : "Just browse for now").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primaryPill)
                .padding(.top, 8)
                .accessibilityIdentifier("welcome-finish")
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, sizeClass == .compact ? 20 : 40)
            .padding(.top, 24).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .ambientBackground()
        .task(id: app.putio != nil) { putioName = try? await app.putio?.accountInfo().username }
        .sheet(item: $adding) { sheet in
            switch sheet {
            case .jellyfin: AddJellyfinView()
            case .plex: AddPlexView()
            case .webdav: AddWebDAVView()
            }
        }
        .addFolderFlow(isPresented: $addingFolder)
    }

    @ViewBuilder private func card(_ choice: LibraryChoice) -> some View {
        switch choice.kind {
        case .putio where !choice.isAdded:
            // put.io's own sign-in page in a web sheet; the library loads right after.
            PutioSignInButton { LibraryCard(choice: choice) }.buttonStyle(.lift)
        case .putio, .plex where choice.isAdded:
            // One account each: already there.
            LibraryCard(choice: choice)
        case .plex: Button { adding = .plex } label: { LibraryCard(choice: choice) }.buttonStyle(.lift)
        case .jellyfin: Button { adding = .jellyfin } label: { LibraryCard(choice: choice) }.buttonStyle(.lift)
        case .webdav: Button { adding = .webdav } label: { LibraryCard(choice: choice) }.buttonStyle(.lift)
        case .folder: Button { addingFolder = true } label: { LibraryCard(choice: choice) }.buttonStyle(.lift)
        }
    }
}

/// One kind of library: a symbol, its name, and what it is, or who (with a check) once added.
private struct LibraryCard: View {
    let choice: LibraryChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                Image(systemName: LibraryLook.symbol(choice.kind))
                    .font(.title2.weight(.semibold))
                    .frame(width: 52, height: 52)
                    .background(LibraryLook.tint(choice.kind).opacity(0.28), in: Circle())
                Spacer()
                if choice.isAdded {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(.white, Theme.good)
                } else {
                    Image(systemName: "plus.circle").font(.title2).foregroundStyle(.white.opacity(0.5))
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(LibraryLook.name(choice.kind)).font(.headline).foregroundStyle(.white)
                Text(choice.detail ?? LibraryLook.line(choice.kind))
                    .font(.footnote)
                    .foregroundStyle(choice.isAdded ? Theme.good : .white.opacity(0.6))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .glassRounded(22)
        .overlay {
            if choice.isAdded { RoundedRectangle(cornerRadius: 22).strokeBorder(Theme.good.opacity(0.6), lineWidth: 1.5) }
        }
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(LibraryLook.name(choice.kind)), \(choice.isAdded ? "added, \(choice.detail ?? "")" : LibraryLook.line(choice.kind))")
        .accessibilityIdentifier("library-\(choice.kind.rawValue)")
    }
}
