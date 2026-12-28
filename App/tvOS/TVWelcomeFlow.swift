import AMDBCore
import AMDBKit
import SwiftUI

/// First launch on Apple TV: a welcome over drifting posters, then "Where are your movies?" with a card for each kind
/// of library the TV can use (no folders: there's no Files app). Start watching needs at least one.
struct TVWelcomeFlow: View {
    let finish: () -> Void
    @State private var showsLibraries = false

    var body: some View {
        ZStack {
            if showsLibraries {
                TVLibraryPicker(finish: finish)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                TVWelcomeScreen(next: { withAnimation(.smooth) { showsLibraries = true } })
                    .transition(.opacity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .onExitCommand { if showsLibraries { withAnimation(.smooth) { showsLibraries = false } } }
    }
}

private struct TVWelcomeScreen: View {
    let next: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PosterWall()
            VStack(alignment: .leading, spacing: 26) {
                ArcanaMark(height: 190, deals: true)
                ArcanaWordmark(height: 104).foregroundStyle(Brand.cream).padding(.top, 10)
                Text("Your movies and shows, from everywhere.")
                    .font(.system(size: 38, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                Button(action: next) { Text("Get started").frame(minWidth: 360) }
                    .tvPill()
                    .focused($focused)
                    .padding(.top, 20)
            }
            .padding(.horizontal, 120)
            .padding(.bottom, 110)
        }
        .onAppear { focused = true }
    }
}

private struct TVLibraryPicker: View {
    let finish: () -> Void
    @Environment(AppModel.self) private var app
    @State private var putioName: String?
    @State private var opened: LibraryKind?

    var body: some View {
        let choices = app.libraryChoices(putioName: putioName, includeFolders: false)
        let anyAdded = choices.contains { $0.isAdded }
        VStack(alignment: .leading, spacing: 44) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Where are your movies?").font(.system(size: 76, weight: .bold))
                Text("Add as many as you like. You can change them later in Settings → Media Servers.")
                    .font(.system(size: 30)).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing: 40) {
                ForEach(choices) { choice in
                    Button {
                        // put.io and Plex are one account each: once added, there's nothing more to do here.
                        if !(choice.isAdded && (choice.kind == .putio || choice.kind == .plex)) { opened = choice.kind }
                    } label: {
                        TVLibraryCard(choice: choice)
                    }
                    .buttonStyle(.card)
                    .accessibilityIdentifier("library-\(choice.kind.rawValue)")
                }
            }
            Button(action: finish) { Text("Start watching").frame(minWidth: 360) }
                .tvPill()
                .disabled(!anyAdded)
                .accessibilityIdentifier("welcome-finish")
            if !anyAdded {
                Text("Add a library to start.").font(.system(size: 26)).foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 120)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.black.ignoresSafeArea())
        .task(id: app.putio != nil) { putioName = try? await app.putio?.accountInfo().username }
        .fullScreenCover(item: $opened) { kind in
            NavigationStack {
                switch kind {
                case .putio: TVPutioCodeView().onChange(of: app.putio != nil) { _, on in if on { opened = nil } }
                case .plex: TVAddPlexView()
                case .jellyfin: TVAddJellyfinView()
                case .webdav: TVAddWebDAVView()
                case .folder: EmptyView()
                }
            }
        }
    }
}

private struct TVLibraryCard: View {
    let choice: LibraryChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                Image(systemName: LibraryLook.symbol(choice.kind))
                    .font(.system(size: 54, weight: .semibold))
                    .frame(width: 108, height: 108)
                    .background(LibraryLook.tint(choice.kind).opacity(0.3), in: Circle())
                Spacer()
                Image(systemName: choice.isAdded ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 44))
                    .foregroundStyle(choice.isAdded ? AnyShapeStyle(Theme.good) : AnyShapeStyle(.white.opacity(0.5)))
            }
            Spacer(minLength: 0)
            Text(LibraryLook.name(choice.kind)).font(.system(size: 38, weight: .bold))
            Text(choice.detail ?? LibraryLook.line(choice.kind))
                .font(.system(size: 26))
                .foregroundStyle(choice.isAdded ? Theme.good : .white.opacity(0.65))
                .lineLimit(1)
        }
        .padding(30)
        .frame(width: 400, height: 320, alignment: .topLeading)
        .background(.white.opacity(0.08))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(LibraryLook.name(choice.kind)), \(choice.isAdded ? "added, \(choice.detail ?? "")" : LibraryLook.line(choice.kind))")
    }
}
