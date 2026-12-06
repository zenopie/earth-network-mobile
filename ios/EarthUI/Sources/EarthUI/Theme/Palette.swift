import SwiftUI

/// Cash App-inspired high-contrast minimal palette:
/// Pure white canvas (#FFFFFF), jet black ink (#000000), soft borderless
/// neutral surfaces (#F3F3F3), and one unmistakable vibrant green (#00D632).
enum Palette {

    static func hex(_ value: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255,
            opacity: 1
        )
    }

    enum Base {
        static let bone = hex(0xFFFFFF)
        static let concrete = hex(0xF4F4F4)
        static let obsidian = hex(0x000000)
        static let brand = hex(0x00D632)
    }

    /// Pure neutral grays for light mode — zero muddy tint.
    enum Gray {
        static let g50 = hex(0xF7F7F7)
        static let g100 = hex(0xF2F2F2)
        static let g200 = hex(0xE8E8E8)
        static let g300 = hex(0xD4D4D4)
        static let g400 = hex(0xA3A3A3)
        static let g500 = hex(0x888888)
        static let g600 = hex(0x6E6E6E)
        static let g700 = hex(0x525252)
        static let g800 = hex(0x262626)
        static let g900 = hex(0x111111)
    }

    /// True-black neutral ramp for dark mode.
    enum Shark {
        static let s50 = hex(0xFFFFFF)
        static let s100 = hex(0xEDEDED)
        static let s200 = hex(0xCCCCCC)
        static let s300 = hex(0x9E9E9E)
        static let s400 = hex(0x787878)
        static let s600 = hex(0x4A4A4A)
        static let s700 = hex(0x2E2E2E)
        static let s800 = hex(0x1E1E1E)
        static let s900 = hex(0x141414)
    }

    enum SharkShade {
        static let dp06 = hex(0x161616)
        static let dp12 = hex(0x222222)
    }

    enum Brand {
        static let b25 = hex(0xF2FEF5)
        static let b50 = hex(0xE3FBE9)
        static let b100 = hex(0xC2F7CE)
        static let b300 = hex(0x00E038)
        static let b500 = hex(0x00D632)
        static let b600 = hex(0x00B82B)
        static let b700 = hex(0x009923)
        static let b800 = hex(0x007A1C)
    }

    /// Chart series, in a fixed colourblind-safe order.
    enum Series {
        static let all: [Color] = [
            hex(0x2A78D6),
            hex(0xEB6834),
            hex(0x1BAF7A),
            hex(0xEDA100),
            hex(0xE87BA4),
            hex(0x008300),
            hex(0x4A3AA7),
            hex(0xE34948),
        ]

        static func slot(_ index: Int) -> Color {
            index < all.count ? all[index] : Gray.g400
        }
    }

    enum Error {
        static let e50 = hex(0xFDECEA)
        static let e300 = hex(0xF7B8B1)
        static let e600 = hex(0xE02424)
        static let e700 = hex(0xB4231A)
    }

    enum Warning {
        static let w50 = hex(0xFEF3C7)
        static let w300 = hex(0xFBBF24)
        static let w700 = hex(0x92400E)
    }
}
