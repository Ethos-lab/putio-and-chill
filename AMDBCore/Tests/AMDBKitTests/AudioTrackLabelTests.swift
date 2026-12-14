import Foundation
import Testing
@testable import AMDBKit

/// The Audio menu's rows: language, name, channels ("English · Stereo", "Spanish · Commentary · 5.1").
struct AudioTrackLabelTests {
    private let english = Locale(identifier: "en_US")

    private func labels(_ tracks: [AudioTrackInfo]) -> [String] { AudioTrackLabel.labels(tracks, locale: english) }

    @Test func languageNameAndChannels() {
        #expect(labels([AudioTrackInfo(language: "eng", channels: 2),
                        AudioTrackInfo(language: "spa", name: "Commentary", channels: 6)])
            == ["English · Stereo", "Spanish · Commentary · 5.1"])
    }

    @Test func twoAndThreeLetterCodesAndTags() {
        #expect(labels([AudioTrackInfo(language: "en"), AudioTrackInfo(language: "pt-BR"), AudioTrackInfo(language: "ger"),
                        AudioTrackInfo(language: "fre", channels: 8)])
            == ["English", "Portuguese (Brazil)", "German", "French · 7.1"])
    }

    @Test func channelWords() {
        #expect(AudioTrackLabel.channelsText(1) == "Mono")
        #expect(AudioTrackLabel.channelsText(2) == "Stereo")
        #expect(AudioTrackLabel.channelsText(6) == "5.1")
        #expect(AudioTrackLabel.channelsText(8) == "7.1")
        #expect(AudioTrackLabel.channelsText(nil) == nil)
        #expect(AudioTrackLabel.channelsText(0) == nil)
        #expect(AudioTrackLabel.channelsText(4) == "4 channels")
    }

    /// A name that only repeats the language (or its code, or the channels) adds nothing; one that starts with the
    /// language keeps the rest ("Spanish Commentary" → "Commentary").
    @Test func namesThatRepeatTheLanguageAreDropped() {
        #expect(labels([AudioTrackInfo(language: "en", name: "English", channels: 2),
                        AudioTrackInfo(language: "es", name: "spa", channels: 6),
                        AudioTrackInfo(language: "es", name: "Spanish Commentary"),
                        AudioTrackInfo(language: "de", name: "5.1", channels: 6),
                        AudioTrackInfo(language: "fr", name: "  ")])
            == ["English · Stereo", "Spanish · 5.1", "Spanish · Commentary", "German · 5.1", "French"])
    }

    /// put.io-style names that carry the layout in brackets: "English (5.1)" reads "English · 5.1", and a name's own
    /// layout fills in channels the stream doesn't tell.
    @Test func layoutInTheName() {
        #expect(labels([AudioTrackInfo(language: "en", name: "English (5.1)")]) == ["English · 5.1"])
        #expect(labels([AudioTrackInfo(language: "en", name: "English (5.1)", channels: 6)]) == ["English · 5.1"])
        #expect(labels([AudioTrackInfo(language: "es", name: "Spanish (Commentary)"),
                        AudioTrackInfo(language: "fr", name: "Commentary (5.1)"),
                        AudioTrackInfo(language: "de", name: "Stereo"),
                        AudioTrackInfo(language: "it", name: "Italian 2.0", channels: 2)])
            == ["Spanish · Commentary", "French · Commentary · 5.1", "German · Stereo", "Italian · Stereo"])
    }

    /// The built-in player names an untitled track "ENG (dca)" or "Track 2 (ac3)": nothing to add.
    @Test func madeUpNamesAreDropped() {
        #expect(labels([AudioTrackInfo(language: "eng", name: "ENG (dca)", channels: 2),
                        AudioTrackInfo(language: "spa", name: "Commentary (Director)", channels: 6),
                        AudioTrackInfo(language: nil, name: "Track 3 (ac3)", channels: 6)])
            == ["English · Stereo", "Spanish · Commentary (Director) · 5.1", "Track 3 · 5.1"])
    }

    /// No language ("und" counts as none): the name, else "Track 2".
    @Test func unknownLanguage() {
        #expect(labels([AudioTrackInfo(language: "und", name: "Director", channels: 2), AudioTrackInfo(language: nil),
                        AudioTrackInfo(language: "", channels: 6)])
            == ["Director · Stereo", "Track 2", "Track 3 · 5.1"])
    }

    /// Two rows that would read the same say their format; still the same, their number.
    @Test func sameLabelsTellTheirFormat() {
        #expect(labels([AudioTrackInfo(language: "en", channels: 6, codec: "DTS"),
                        AudioTrackInfo(language: "en", channels: 6, codec: "Dolby Digital"),
                        AudioTrackInfo(language: "fr", channels: 2, codec: "AAC")])
            == ["English · 5.1 · DTS", "English · 5.1 · Dolby Digital", "French · Stereo"])
        #expect(labels([AudioTrackInfo(language: "en", channels: 2, codec: "AAC"), AudioTrackInfo(language: "en", channels: 2, codec: "AAC")])
            == ["English · Stereo · 1", "English · Stereo · 2"])
    }

    /// ffmpeg codec names (built-in player) and FourCCs (Apple's player) in plain words.
    @Test func codecNames() {
        #expect(AudioTrackLabel.codecName("dts") == "DTS")
        #expect(AudioTrackLabel.codecName("truehd") == "TrueHD")
        #expect(AudioTrackLabel.codecName("ac3") == "Dolby Digital")
        #expect(AudioTrackLabel.codecName("ac-3") == "Dolby Digital")
        #expect(AudioTrackLabel.codecName("eac3") == "Dolby Digital+")
        #expect(AudioTrackLabel.codecName("ec-3") == "Dolby Digital+")
        #expect(AudioTrackLabel.codecName("aac ") == "AAC")
        #expect(AudioTrackLabel.codecName("mp4a") == "AAC")
        #expect(AudioTrackLabel.codecName("pcm_s16le") == "PCM_S16LE")
        #expect(AudioTrackLabel.codecName("") == nil)
    }
}
