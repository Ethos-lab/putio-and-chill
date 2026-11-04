import AMDBCore
import Foundation
import Security
import Testing
@testable import AMDBKit

@Suite struct PlexMinorsTests {
    // MARK: Subtitle text

    private static let windowsArabic = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.windowsArabic.rawValue)))

    @Test func persianSubtitlesInWindows1256Decode() throws {
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nسلام، حال شما چطور است؟ اين يك زيرنويس فارسي است.\n"
        let data = try #require(srt.data(using: Self.windowsArabic))
        #expect(String(data: data, encoding: .utf8) == nil)
        #expect(SubtitleText.decode(data) == srt)
    }

    @Test func otherLegacyEncodingsDecode() throws {
        let russian = "1\n00:00:01,000 --> 00:00:03,000\nПривет, как дела? Это русские субтитры.\n"
        #expect(SubtitleText.decode(try #require(russian.data(using: .windowsCP1251))) == russian)
        let french = "1\n00:00:01,000 --> 00:00:03,000\nCafé crème, déjà vu — à bientôt, señor!\n"
        #expect(SubtitleText.decode(try #require(french.data(using: .windowsCP1252))) == french)
        let utf8 = "1\n00:00:01,000 --> 00:00:03,000\nسلام ☃\n"
        #expect(SubtitleText.decode(Data(utf8.utf8)) == utf8)
        #expect(SubtitleText.decode(Data()) == "")
    }

    // MARK: Keychain

    @Test func serverAndAccountTokensStayOnThisDevice() {
        #expect(KeychainTokenStore.accountAccessibility as String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        // The fixed keys (some synchronized through iCloud Keychain) keep theirs.
        #expect(KeychainTokenStore.keyAccessibility as String == kSecAttrAccessibleAfterFirstUnlock as String)
        let item = Keychain.newItem(Data("t".utf8), service: "s", account: "plex.account", synchronizes: false,
                                    accessibility: KeychainTokenStore.accountAccessibility)
        #expect((item[kSecAttrAccessible as String] as! CFString) as String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(item[kSecAttrSynchronizable as String] == nil)
    }

    // MARK: Routing

    @Test func aTranscodeServedForTheOriginalPlaysInApplesPlayer() {
        #expect(SourceStep.original(.builtIn).served(as: .hls) == .hls)
        #expect(SourceStep.original(.apple).served(as: .hls) == .hls)
        #expect(SourceStep.original(.builtIn).served(as: .original) == .original(.builtIn))
        #expect(SourceRoute.after(failed: SourceStep.original(.builtIn).served(as: .hls)) == .fail)
    }
}
