// Kinds — the kinds of file songs come in: what servers call them, what they are by their first bytes, and which can be read here.

import AudioToolbox
import Foundation

enum Kinds {
    /// Servers name them by the file's ending or by what their own tools call it ("mov,mp4,m4a,3gp,3g2,mj2").
    static func named(_ s: String) -> String {
        let s = s.lowercased()
        if s.contains("m4a") || s.contains("mp4") || s == "alac" || s == "m4b" { return "m4a" }
        switch s { case "aif", "aifc": return "aiff"; case "oga", "vorbis": return "ogg"; case "wave": return "wav"; case "adts": return "aac"; default: return s.split(separator: ",").first.map(String.init) ?? "" }
    }
    /// What it really is; nil: something else. `said`: what it is called, which counts where tags stand in front of the sound.
    static func of(_ b: [UInt8], _ said: String = "") -> String? {
        guard b.count >= 12 else { return nil }
        func at(_ i: Int, _ s: String) -> Bool { b.count >= i + s.utf8.count && Array(s.utf8) == Array(b[i..<i + s.utf8.count]) }
        if at(0, "fLaC") { return "flac" }
        if at(0, "OggS") { return b.count >= 36 && at(28, "OpusHead") ? "opus" : "ogg" }
        if at(4, "ftyp") { return "m4a" }
        if at(0, "RIFF"), at(8, "WAVE") { return "wav" }
        if at(0, "FORM") { return "aiff" }
        if at(0, "caff") { return "caf" }
        if at(0, "ID3") { return ["flac", "aac"].contains(said) ? said : "mp3" }
        if b[0] == 0xff, b[1] & 0xf6 == 0xf0 { return "aac" }
        if b[0] == 0xff, b[1] & 0xe0 == 0xe0, b[1] & 0x06 != 0 { return "mp3" }
        return nil
    }
    /// The system came to know Ogg files late, and not every system that opens them can read what is in them: iOS reads Opus, the Mac Vorbis as well.
    private static let ogg = list(kAudioFileGlobalInfo_ReadableTypes, file: true).contains(0x4f676766)                      // 'Oggf'
    private static let read = list(kAudioFormatProperty_DecodeFormatIDs, file: false)
    static let opus = ogg && read.contains(kAudioFormatOpus)
    #if os(macOS)
    static let vorbis = ogg
    #else
    static let vorbis = false                                       // its list of decoders names it at times all the same; tried on iOS 27, it cannot
    #endif
    private static func list(_ what: UInt32, file: Bool) -> [UInt32] {
        var size: UInt32 = 0
        guard (file ? AudioFileGetGlobalInfoSize(what, 0, nil, &size) : AudioFormatGetPropertyInfo(what, 0, nil, &size)) == noErr, size > 0 else { return [] }
        var all = [UInt32](repeating: 0, count: Int(size) / 4)
        return (file ? AudioFileGetGlobalInfo(what, 0, nil, &size, &all) : AudioFormatGetProperty(what, 0, nil, &size, &all)) == noErr ? all : []
    }
    /// Can be played as it is. Of any other the server is asked for an MP3.
    static func played(_ k: String) -> Bool {
        switch k { case "flac", "mp3", "m4a", "aac", "wav", "aiff", "caf": true; case "ogg": vorbis; case "opus": opus; default: false }
    }
    static func lossless(_ k: String) -> Bool { ["flac", "wav", "aiff", "caf", "ape", "wv", "tta", "dsf", "dff"].contains(k) }
}
