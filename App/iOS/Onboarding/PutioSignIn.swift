import AMDBCore
import AMDBKit
import AuthenticationServices
import SwiftUI

/// Opens put.io's own sign-in page in a web sheet; the token it sends back signs the app in and the library loads
/// right away. Usable anywhere something needs put.io (Home, Library, title pages, Settings).
struct PutioSignInButton<Content: View>: View {
    @ViewBuilder let label: () -> Content
    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Button { Task { await signIn() } } label: { label() }
            .disabled(busy)
            .alert("Couldn't sign in", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }

    private func signIn() async {
        busy = true
        defer { busy = false }
        do {
            let token = try await PutioWebSignIn.requestToken(webAuthenticationSession, ephemeral: false)
            await app.signInToPutio(token: token)
        } catch PutioWebSignIn.Problem.noToken {
            problem = "put.io didn't return a sign-in. Try again."
        } catch where PutioWebSignIn.isCancelled(error) {
            return
        } catch {
            problem = error.localizedDescription
        }
    }
}

extension PutioSignInButton where Content == Label<Text, Image> {
    init(_ title: String = "Sign in with put.io") {
        self.init { Label(title, systemImage: "person.crop.circle.badge.checkmark") }
    }
}

/// put.io's own sign-in page in a web sheet, for signing in (`PutioSignInButton`) and for "Forgot PIN?".
enum PutioWebSignIn {
    enum Problem: Error { case noToken }

    /// The token put.io sends back (`Problem.noToken` when it sent none). `ephemeral`: a private browser session with
    /// none of the browser's put.io cookies, so put.io asks for the account's password every time ("Forgot PIN?": a
    /// child can't get through with a tap on Allow). Otherwise the shared session, as signing in always did.
    static func requestToken(_ session: WebAuthenticationSession, ephemeral: Bool) async throws -> String {
        let url = PutioClient.authorizeURL(clientID: PutioConfig.clientID, redirectURI: PutioConfig.redirectURI)
        // nil: the system's default (shared) session, unchanged for signing in.
        let callback = try await session.authenticate(using: url, callbackURLScheme: PutioConfig.callbackScheme,
                                                      preferredBrowserSession: ephemeral ? .ephemeral : nil)
        guard let token = PutioClient.token(fromCallback: callback) else { throw Problem.noToken }
        return token
    }

    /// The person closed the web sheet: nothing to say.
    static func isCancelled(_ error: any Error) -> Bool {
        (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
    }
}

/// Where a put.io feature would be (Home, Library, Files): what it needs and a way in.
struct SignInCard: View {
    let title: String
    let message: String
    /// A Jellyfin server is another way to connect, except where only put.io works (Files, Trash, Downloads).
    var offersJellyfin = false
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "play.square.stack").font(.title3)
                Text(title).font(.headline)
            }
            Text(message).font(.footnote).foregroundStyle(.white.opacity(0.7))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(alignment: .leading, spacing: 10) { buttons }
            }
        }
        .padding(18)
        .frame(maxWidth: 640, alignment: .leading)
        .glassRounded()
        // The add forms open from `MainView` (`Router.addSource`): adding the first source signs the app in and takes
        // this card away, which would close a sheet presented here in the middle of saving.
    }

    @ViewBuilder private var buttons: some View {
        PutioSignInButton().buttonStyle(.primaryPill)
        if offersJellyfin {
            Button { router.addSource = .jellyfin } label: { Label("Add Jellyfin Server", systemImage: "plus.circle") }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("add-jellyfin-server")
            Button { router.addSource = .plex } label: { Label("Add Plex Account", systemImage: "plus.circle") }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("add-plex-account")
            // WebDAV and Files folders stay in one compact menu so the card doesn't grow.
            Menu {
                Button { router.addSource = .webdav } label: { Label("Add WebDAV Server", systemImage: "externaldrive.connected.to.line.below") }
                    .accessibilityIdentifier("add-webdav-server")
                Button { router.addingFolder = true } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                    .accessibilityIdentifier("add-folder")
            } label: { Label("More Media Servers", systemImage: "ellipsis.circle") }
                .buttonStyle(.glassPill)
                .accessibilityIdentifier("more-sources")
        }
    }
}

/// A screen that only works with put.io (Files, Trash, Downloads) shows this instead while signed out.
struct SignInPage: View {
    let title: String
    let message: String
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(title).font(.system(size: sizeClass == .compact ? 34 : 48, weight: .ultraLight)).tracking(3)
            SignInCard(title: "Sign in with put.io", message: message)
            Spacer()
        }
        .padding(.horizontal, Metrics.gutter(sizeClass))
        .padding(.top, 72)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .topLeading) { BackButton() }
    }
}

/// On a title page with nothing connected, where Play would be: points to Settings → Media Servers.
struct SignInToPlayNote: View {
    @Environment(Router.self) private var router

    var body: some View {
        Button { router.showSettings = true } label: {
            Label("Add a media server in Settings → Media Servers to play your videos", systemImage: "person.crop.circle.badge.checkmark")
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 11)
                .glassRounded(22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.lift)
        .accessibilityIdentifier("sign-in-to-play")
    }
}
