import Foundation

public enum F1RacingPalette {
    public static func teamRGB(_ id: String?) -> UInt32? {
        switch id?.lowercased() {
        case "ferrari": return 0xef4147
        case "red_bull": return 0x4877df
        case "mercedes": return 0x4ddac4
        case "mclaren": return 0xff8c35
        case "aston_martin", "aston_martin_f1_team": return 0x28b685
        case "williams": return 0x46a4f5
        case "alpine": return 0xf28bb8
        case "rb", "racing_bulls", "alphatauri", "toro_rosso": return 0x6e9af9
        case "haas": return 0xc6c8cd
        case "sauber", "kick_sauber": return 0x63db68
        case "audi": return 0xe73d49
        case "cadillac": return 0xc5b49b
        default: return nil
        }
    }

    public static func circuitRGB(_ id: String) -> UInt32 {
        switch id.lowercased() {
        case "bahrain", "sakhir": return 0xe54c40
        case "jeddah": return 0x24a86d
        case "albert_park": return 0xeab657
        case "suzuka", "shanghai", "villeneuve", "monaco": return 0xe54c48
        case "miami", "las_vegas", "vegas": return 0x5276d5
        case "losail", "lusail": return 0xaa365b
        case "yas_marina": return 0x399e69
        default: break
        }
        let values: [UInt32] = [0xf04e40, 0x4480ed, 0x3bb7a8, 0xeab657, 0xd853a0, 0x8768e3]
        return values[id.utf8.reduce(0) { ($0 + Int($1)) % values.count }]
    }
}
