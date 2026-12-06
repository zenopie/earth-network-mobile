package network.erth.wallet.ui.theme

import androidx.compose.ui.graphics.Color

/**
 * The accent, and there is only one.
 *
 * Aligned with erth.network: warm archival porcelain ground (#F8F8F5),
 * pure elevated white surfaces (#FFFFFF), deep forest-obsidian ink (#0B1610),
 * and one disciplined Earth Sprout accent (#00822D / #E4FBEA).
 */
object EarthAccent {
    /** Behind an icon, a pill, or a figures card. Sprout 50. */
    val tint = Color(0xFFE4FBEA)

    /** Hairline accent border for tinted pills and hero marks. */
    val tintBorder = Color(0x3800822D)

    /** The primary brand ink and CTA fill. Sprout 700. */
    val ink = Color(0xFF00822D)

    /** Luminous live-status dot (Synced). */
    val live = Color(0xFF22D170)

    /** Pure elevated card surface over the warm porcelain ground. */
    val surface = Color(0xFFFFFFFF)

    /** Deep alpine obsidian for high-contrast highlights. */
    val obsidian = Color(0xFF08120D)

    val warnTint = Color(0xFFFEF0C7)
    val warnInk = Color(0xFF93370D)
}
