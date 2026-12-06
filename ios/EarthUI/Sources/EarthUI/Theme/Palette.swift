import SwiftUI

/// The raw ramps, ported from `ui/designsystem/theme/colors/EarthColorPalette.kt`.
///
/// The Android app vendors Zashi's design system and re-skins its palette to
/// the Sprout ramps — Zcash gold becomes Earth green, and the warm olive
/// neutrals become green-biased ones. Only the ramps come across here: 7,000
/// lines of Compose components have no SwiftUI equivalent worth transliterating,
/// but the colours are what make the two apps look like one product.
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
        static let concrete = hex(0xF8F8F5)
        static let obsidian = hex(0x0B1610)
        static let brand = hex(0x00822D)
    }

    /// Neutrals for light mode.
    enum Gray {
        static let g50 = hex(0xF8F8F5)
        static let g100 = hex(0xEFF2EE)
        static let g200 = hex(0xE0E6DF)
        static let g300 = hex(0xC5CEC4)
        static let g400 = hex(0xA2AEA5)
        static let g500 = hex(0x7D8C83)
        static let g600 = hex(0x62746A)
        static let g700 = hex(0x4F6157)
        static let g800 = hex(0x394B41)
        static let g900 = hex(0x1A2820)
    }

    /// Neutrals for dark mode. Alpine obsidian ramp.
    enum Shark {
        static let s50 = hex(0xF3F6F4)
        static let s100 = hex(0xE1E8E3)
        static let s200 = hex(0xC7D2CB)
        static let s300 = hex(0xA5B5AB)
        static let s400 = hex(0x83968B)
        static let s600 = hex(0x46594E)
        static let s700 = hex(0x2C3F34)
        static let s800 = hex(0x172B20)
        static let s900 = hex(0x0F1E16)
    }

    /// Elevation shades for dark mode surfaces.
    enum SharkShade {
        static let dp06 = hex(0x112119)
        static let dp12 = hex(0x182E22)
    }

    enum Brand {
        static let b25 = hex(0xF3FCF6)
        static let b50 = hex(0xE4FBEA)
        static let b100 = hex(0xCBEFD6)
        static let b300 = hex(0x22D170)
        static let b500 = hex(0x00822D)
        static let b600 = hex(0x006B25)
        static let b700 = hex(0x00541D)
        static let b800 = hex(0x04441A)
    }

    /// Chart series, in a fixed order that must not be reordered or cycled.
    ///
    /// The order *is* the colourblind-safety mechanism: it was validated as a
    /// sequence, adjacent pair by adjacent pair, under simulated protanopia and
    /// deuteranopia. Leading with the brand green was tried and measured — it
    /// drops the worst adjacent pair from ΔE 9.1 to 6.1, into the band that is
    /// only legal with a secondary encoding — so green stays at slot 6 and the
    /// chart wears blue first.
    ///
    /// These are deliberately *not* the accent. Identity needs distinct hues:
    /// stepping one hue's opacity per slice is a sequential ramp doing a
    /// categorical job, and leaves adjacent slices nearly indistinguishable. The one-accent rule still holds everywhere
    /// else — this is the inside of a chart, where hue carries meaning.
    ///
    /// Three of these sit below 3:1 on white, which is allowed only because the
    /// legend names every slice and its share beside the ring. Do not use the
    /// chart without its legend.
    enum Series {
        static let all: [Color] = [
            hex(0x2A78D6), // blue
            hex(0xEB6834), // orange
            hex(0x1BAF7A), // aqua
            hex(0xEDA100), // yellow
            hex(0xE87BA4), // magenta
            hex(0x008300), // green
            hex(0x4A3AA7), // violet
            hex(0xE34948), // red
        ]

        /// Slot `index`, or a neutral past the eighth.
        ///
        /// Never cycled. A ninth slice reusing slot 1's blue would claim to be
        /// the same thing as the first, which is worse than reading as "one of
        /// the rest" — if a stream ever grows past eight options, the fix is to
        /// fold the tail into an "Other" slice rather than to invent a hue.
        static func slot(_ index: Int) -> Color {
            index < all.count ? all[index] : Gray.g400
        }
    }

    enum Error {
        static let e50 = hex(0xFDECEA)
        static let e300 = hex(0xF7B8B1)
        static let e600 = hex(0xD93025)
        static let e700 = hex(0xB4231A)
    }

    enum Warning {
        static let w50 = hex(0xFEF0C7)
        static let w300 = hex(0xFEC84B)
        static let w700 = hex(0x93370D)
    }
}
