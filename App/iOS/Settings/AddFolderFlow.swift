import AMDBKit
import SwiftUI
import UniformTypeIdentifiers

/// Presents the system's folder picker (`.fileImporter`, which works the same on iPhone, iPad and the Mac; the folder
/// is opened in place, nothing is copied) and adds the picked folder. The picked URL is security-scoped:
/// `FolderAccess` starts and stops its access around making the bookmark (and the duplicate check).
private struct AddFolderFlow: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(AppModel.self) private var app
    @State private var problem: String?

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $isPresented, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
                switch result {
                case let .success(urls):
                    guard let url = urls.first else { return }
                    Task {
                        guard app.registry.supportsFolders else { problem = "Folders aren't available in the demo."; return }
                        do { try await app.registry.addFolder(url: url) } catch {
                            problem = error.localizedDescription
                        }
                    }
                case let .failure(error):
                    problem = error.localizedDescription
                }
            }
            .alert("Can't add this folder", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }
}

extension View {
    /// Presents the Files folder picker and adds the picked folder; a folder that can't be added says why.
    func addFolderFlow(isPresented: Binding<Bool>) -> some View { modifier(AddFolderFlow(isPresented: isPresented)) }
}

enum FolderText {
    static let hint = "Pick a folder from Files: iCloud Drive, a USB drive, or a server you connected in Files (Connect to Server)."
}
