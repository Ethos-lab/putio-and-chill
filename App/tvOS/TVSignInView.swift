import AMDBCore
import AMDBKit
import SwiftUI

/// Sign in to put.io from inside the app (a put.io feature asked for it): the code screen, with the media servers as
/// other ways in.
struct TVSignInView: View {
    var body: some View { TVPutioCodeView(showsOtherWays: true) }
}

/// Sign in to put.io without typing a password on the TV: enter the code at put.io/link on a phone or computer,
/// or scan the QR code. `showsOtherWays`: Add Jellyfin / Plex / WebDAV buttons under it (the welcome flow has cards).
struct TVPutioCodeView: View {
    var showsOtherWays = false
    @Environment(AppModel.self) private var app
    @State private var signIn: DeviceSignIn?
    @State private var addingJellyfin = false
    @State private var addingPlex = false
    @State private var addingWebDAV = false

    var body: some View {
        HStack(alignment: .center, spacing: 120) {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 28) {
                    ArcanaMark(height: 92)
                    ArcanaWordmark(height: 66).foregroundStyle(Brand.cream)
                }
                Text("Sign in to put.io").font(.system(size: 40, weight: .semibold))
                VStack(alignment: .leading, spacing: 14) {
                    Label("On your phone or computer, go to put.io/link", systemImage: "1.circle")
                    Label("Enter this code", systemImage: "2.circle")
                }
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(TVMetrics.secondaryText)
                switch signIn?.phase {
                case let .waiting(code):
                    Text(code.code)
                        .font(.system(size: 120, weight: .semibold, design: .monospaced))
                        .tracking(18)
                        .accessibilityLabel("Code \(code.code.map(String.init).joined(separator: " "))")
                    Text("This screen continues by itself once the code is entered.")
                        .font(.callout).foregroundStyle(.secondary)
                case let .failed(message):
                    Text(message)
                    Button("Try Again") { signIn?.start() }.tvPill()
                default:
                    ProgressView()
                }
                // No put.io account (or not only put.io): a media server is another way in.
                if showsOtherWays {
                HStack(spacing: 24) {
                    Button { addingJellyfin = true } label: { Label("Add Jellyfin Server", systemImage: "plus.circle") }
                        .tvPill()
                        .accessibilityIdentifier("add-jellyfin-server")
                    Button { addingPlex = true } label: { Label("Add Plex Account", systemImage: "plus.circle") }
                        .tvPill()
                        .accessibilityIdentifier("add-plex-account")
                }
                .padding(.top, 20)
                // On its own row (as on the sign-in card), so three pills don't overflow the column.
                Button { addingWebDAV = true } label: { Label("Add WebDAV Server", systemImage: "plus.circle") }
                    .tvPill()
                    .accessibilityIdentifier("add-webdav-server")
                }
            }
            .frame(maxWidth: 900, alignment: .leading)

            if case let .waiting(code) = signIn?.phase, let qr = code.qrCodeURL {
                TVPutioQRCode(url: qr)
            }
        }
        .padding(100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvPageBackground()
        .task {
            let session = DeviceSignIn(appID: "9877") { [app] token in app.setToken(token, for: .putio) }
            signIn = session
            session.start()
        }
        .onDisappear { signIn?.cancel() }
        .fullScreenCover(isPresented: $addingJellyfin) {
            NavigationStack { TVAddJellyfinView() }
        }
        .fullScreenCover(isPresented: $addingPlex) { NavigationStack { TVAddPlexView() } }
        .fullScreenCover(isPresented: $addingWebDAV) { NavigationStack { TVAddWebDAVView() } }
    }
}

/// put.io's QR code for the sign-in code (scanned on a phone instead of typing it at put.io/link).
struct TVPutioQRCode: View {
    let url: URL

    var body: some View {
        VStack(spacing: 18) {
            AsyncImage(url: url) { image in
                image.resizable().interpolation(.none).scaledToFit()
            } placeholder: {
                RoundedRectangle(cornerRadius: 24).fill(.white.opacity(0.08))
            }
            .frame(width: 420, height: 420)
            .padding(24)
            .background(.white, in: RoundedRectangle(cornerRadius: 32))
            Text("Or scan with your phone").font(.callout).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where a put.io feature would be (Files, Trash): what it needs and a way in.
struct TVSignInCard: View {
    let title: String
    let message: String
    /// A Jellyfin server is another way to connect, except where only put.io works (Files).
    var offersJellyfin = true
    @Environment(TVRouter.self) private var router
    @State private var addingJellyfin = false
    @State private var addingPlex = false
    @State private var addingWebDAV = false

    var body: some View {
        HStack(alignment: .center, spacing: 40) {
            Image(systemName: "play.square.stack").font(.system(size: 60, weight: .light))
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 32, weight: .bold))
                Text(message).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 24) {
                    Button { router.showSignIn = true } label: {
                        Label("Sign In with put.io", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .tvPill()
                    .accessibilityIdentifier("sign-in")
                    if offersJellyfin {
                        Button { addingJellyfin = true } label: { Label("Add Jellyfin Server", systemImage: "plus.circle") }
                            .tvPill()
                            .accessibilityIdentifier("add-jellyfin-server")
                        Button { addingPlex = true } label: { Label("Add Plex Account", systemImage: "plus.circle") }
                            .tvPill()
                            .accessibilityIdentifier("add-plex-account")
                    }
                }
                .padding(.top, 14)
                // On its own row, so the first row keeps its width.
                if offersJellyfin {
                    Button { addingWebDAV = true } label: { Label("Add WebDAV Server", systemImage: "plus.circle") }
                        .tvPill()
                        .accessibilityIdentifier("add-webdav-server")
                }
            }
        }
        .padding(40)
        .frame(maxWidth: 1400, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.white.opacity(0.07)))
        .focusSection()
        .fullScreenCover(isPresented: $addingJellyfin) { NavigationStack { TVAddJellyfinView() } }
        .fullScreenCover(isPresented: $addingPlex) { NavigationStack { TVAddPlexView() } }
        .fullScreenCover(isPresented: $addingWebDAV) { NavigationStack { TVAddWebDAVView() } }
    }
}

/// A page that only works with put.io (Files, Trash) shows this without put.io.
struct TVSignInPage: View {
    let title: String
    let message: String
    var cardTitle = "Sign in with put.io"
    var offersJellyfin = false

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            TVPageHeader(title: title)
            TVSignInCard(title: cardTitle, message: message, offersJellyfin: offersJellyfin)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TVMetrics.edge)
        .padding(.vertical, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .tvPageBackground()
    }
}
