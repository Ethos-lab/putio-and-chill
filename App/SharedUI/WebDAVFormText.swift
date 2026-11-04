import Foundation

/// What the WebDAV form says (iPhone, iPad, Mac and Apple TV).
enum WebDAVFormText {
    static let security = "On your home network http:// works; your password is sent unencrypted there. Use https:// when you can."
    static let demo = "Adding a WebDAV server isn't available in the demo."

    static func footer(editing: Bool) -> String {
        editing ? security + " Leave the password empty to keep the saved one." : security
    }
}
