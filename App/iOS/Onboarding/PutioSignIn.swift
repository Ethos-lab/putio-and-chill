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
            let callback = try await webAuthenticationSession.authenticate(
                using: PutioClient.authorizeURL(clientID: PutioConfig.clientID, redirectURI: PutioConfig.redirectURI),
                callbackURLScheme: PutioConfig.callbackScheme)
            guard let token = PutioClient.token(fromCallback: callback) else {
                problem = "put.io didn't return a sign-in. Try again."
                return
            }
            await app.signInToPutio(token: token)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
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

/// Where a put.io feature would be (Home, Library, Files): what it needs and a way in.
struct SignInCard: View {
    let title: String
    let message: String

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
    }

    @ViewBuilder private var buttons: some View {
        PutioSignInButton().buttonStyle(.primaryPill)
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

/// On a title page while signed out, where Play would be.
struct SignInToPlayNote: View {
    var body: some View {
        PutioSignInButton {
            Label("Sign in with put.io to play what's in your library", systemImage: "person.crop.circle.badge.checkmark")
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
