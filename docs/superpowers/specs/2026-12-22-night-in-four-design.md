# House Lights, Now on TV, "Wait, who's that?", Movie Night

User request (2026-12-22): "Add 3,4,5,6" from the ideas list; design approved ("Yes build"). Build order: House Lights,
Now on TV, Ask, Movie Night. Check back only with real AI answers (before Ask's screens) and before any TestFlight upload.

## Global constraints

- Swift 6, SwiftUI + UIKit; logic in AMDBKit, tested with Swift Testing (`cd AMDBCore && swift test`); iOS, tvOS, Mac.
- Works without put.io (other sources), so nothing here may depend on a put.io account.
- Everything stays on the home network or the device. No new server, no analytics, no new account.
- Copy: plain words, never "torrent", no source-site names. App Store: public Apple APIs only.
- Off or invisible until used: House Lights is off by default; Now on TV needs pairing.

## 1. House Lights

- Per device (a home belongs to the device, not a profile): `HouseLightsSettings { enabled, lightIDs, level }`, in
  UserDefaults. HomeKit is not touched (no permission prompt) until the page is opened or the feature is on.
- Playing: chosen lights go to `level` (default 5%; choices Off, 5, 10, 20, 30%). A light that was off stays off, and no
  light is ever made brighter than it was.
- Paused (1 s debounce): up to 30%, or where it was if lower.
- Credits: back to where it was, over 60 s. Only from a found credits start; with an estimate, near the
  end (the last 2 minutes of a film, 30 s of anything under 70 minutes), so a guess never lights the room early.
- Closed, or the app left while not playing: back to where it was. 3 s grace, so Next Episode doesn't flash the lights.
- A light someone changed by hand (reads > 5 points from what we set) is left alone for the rest of the play.
- A light that can't dim: off while playing, back on with the credits or the close, not on a pause.
- "Turn all lights off" (user request, same day): every light in the home goes off instead of dimming the chosen ones. The
  chosen ones still come up on a pause; all rise with the credits and go back on close. With several homes, one is chosen
  first; nothing is guessed.
- Settings page not shown to Guest. Trailers never touch the lights.

## 2. Now on TV

- The Apple TV app advertises `_putiochill._tcp` with Bonjour while it's open; iPhone/iPad/Mac browse for it once paired
  or when "Connect to Apple TV" is opened (so the Local Network prompt comes with a reason).
- Pairing: only while the TV's Settings → Phones → Connect a Phone page is open. Both screens show the same 4-digit
  number, made from the key exchange (Curve25519, the TV commits first), and Allow is pressed on the TV. (Changed from
  typing a code: a 4-digit secret could be guessed by anyone listening; a number compared on two screens can't.)
  The 32-byte key stays in both Keychains; every connection is encrypted with it (ChaChaPoly, new keys per connection).
  Either side can remove the other.
- Messages (Codable, length-prefixed JSON, versioned): TV → phone `state` (title, season/episode, TMDB id, position,
  duration, playing, time stamp; on change and every 5 s), `script` (cues, when they change), `closed`. Phone → TV
  `playPause`, `seek`, `skip`, `needScript`.
- Phone: a "Now on TV" bar above the tab bar while something plays; the page has the scrolling script (the current line
  centred, follows until you scroll; "Back to now"), the cast (TMDB), and the controls. Tap a line = seek to its start.
- Script: the subtitle in use when it's text; else the finder's first text track in the profile's languages; else "No
  script for this one". Subtitle timing offset is applied. Embedded text tracks have no full cue list: same fallback.
- A Kids profile on the TV shares its state like any other. A phone in a Kids profile can control, not open the web.

## 3. Ask and The Story So Far

Parked by the user on 2026-12-22 (nothing built): local AI is off on the Mac, and testing on another device waits.

- Foundation Models (iOS/macOS 26+, Apple Intelligence on); hidden otherwise. Never on Apple TV: asked from Now on TV.
- Given: the cues with `start <= now` (strictly nothing later), never the title. The cast's character names only as
  they appear in those cues. Long scripts: summarised in chunks (map), then answered from the notes and the last 10
  minutes verbatim. Notes are cached per file and position bucket.
- Copy says "from what's been said so far"; the model may know a famous film, so no promise of zero spoilers.
- The Story So Far: earlier episodes' subtitles in the library, else TMDB overviews of watched episodes only.
- GATE: a command-line prototype on real subtitles first; the answers go to the user before any screen is built.

## 4. Movie Night

- The TV hosts a small web page on its Wi-Fi address, shown as a QR code (which carries the room's 4-digit code) and as
  an address with the code to type. Guests need only a browser on the same Wi-Fi. It stops when Movie Night closes.
  (Changed from a random path: nobody can type one. Without the code the page says nothing about the library, and ten
  wrong codes in a minute stop everyone's tries for a while.)
- Someone presses Start on the TV once two people are in; others can still join. A phone not heard from for a minute no
  longer holds up a match, unless its owner had voted on everything.
- Candidates: movies in the library, unwatched first, inside the active profile's age limit; 20 at a time, shuffled. A
  guest sees poster, title, year, runtime, rating: nothing else about the account. Guests pick a name (max 20 characters, escaped).
- First movie everyone in the room (2+) likes: "It's a match", 10 s countdown on the TV, then it plays. No match after
  the list: the top 3 by likes, picked with the remote.
- The server: GET page/state, POST join/vote only; fixed-size bodies (4 KB), max 12 guests, no file access.
