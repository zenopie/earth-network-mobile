/*
 * Vendored from Zodl (https://github.com/zodl-inc/zodl-android)
 * Copyright (c) 2024 Electric Coin Company. Licensed under the MIT License.
 *
 * Adapted for Earth: tactile porcelain squircle tiles with Sprout-tinted
 * circular icon medallions, plus an optional hero Earth Sprout accent fill for
 * signature actions (Claim ANML / Verify).
 */
package network.erth.wallet.ui.designsystem.component

import androidx.annotation.DrawableRes
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.designsystem.util.StringResource
import network.erth.wallet.ui.designsystem.util.getValue
import network.erth.wallet.ui.theme.EarthAccent

@Suppress("MagicNumber")
@Composable
fun EarthBigIconButton(
    state: BigIconButtonState,
    modifier: Modifier = Modifier,
) {
    val interactionSource = remember { MutableInteractionSource() }
    val isPressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (isPressed) 0.96f else 1f,
        animationSpec = spring(stiffness = 600f),
        label = "actionScale",
    )

    val containerColor = when {
        !state.isEnabled -> EarthColors.Surfaces.bgTertiary
        state.accent -> EarthAccent.ink
        else -> EarthAccent.surface
    }
    val borderColor = when {
        !state.isEnabled -> EarthColors.Surfaces.strokeSecondary
        state.accent -> Color(0x28FFFFFF)
        else -> EarthColors.Surfaces.strokePrimary
    }
    val labelColor = when {
        !state.isEnabled -> EarthColors.Text.textSupport
        state.accent -> Color.White
        else -> EarthColors.Text.textPrimary
    }
    val wellColor = when {
        !state.isEnabled -> Color(0x0D0B1610)
        state.accent -> Color(0x24FFFFFF)
        else -> EarthAccent.tint
    }
    val glyphColor = when {
        !state.isEnabled -> EarthColors.Text.textSupport
        state.accent -> Color.White
        else -> EarthAccent.ink
    }

    Surface(
        modifier = modifier.scale(scale),
        onClick = state.onClick,
        enabled = state.isEnabled,
        color = containerColor,
        shape = RoundedCornerShape(20.dp),
        border = BorderStroke(1.dp, borderColor),
        shadowElevation = if (state.isEnabled && !isPressed) 1.dp else 0.dp,
        interactionSource = interactionSource,
    ) {
        Column(
            modifier = Modifier.padding(horizontal = 6.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Box(
                modifier = Modifier
                    .size(36.dp)
                    .background(wellColor, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Image(
                    modifier = Modifier.size(if (state.tint) 19.dp else 23.dp),
                    painter = painterResource(state.icon),
                    colorFilter = if (state.tint) ColorFilter.tint(glyphColor) else null,
                    contentDescription = state.text.getValue(),
                )
            }
            Spacer(Modifier.height(6.dp))
            network.erth.wallet.ui.components.FigureText(
                text = state.text.getValue(),
                style = EarthTypography.textXs,
                fontWeight = if (state.accent && state.isEnabled) FontWeight.SemiBold else FontWeight.Medium,
                color = labelColor,
                maxLines = 1,
                overflow = TextOverflow.Clip,
            )
        }
    }
}

data class BigIconButtonState(
    val text: StringResource,
    @param:DrawableRes val icon: Int,
    val onClick: () -> Unit,
    /** Earth addition: theirs are always live; Earth has actions that wait. */
    val isEnabled: Boolean = true,
    /** Whether to tint the glyph (false for full-colour coin art like ANML). */
    val tint: Boolean = true,
    /** Highlighted Earth Sprout hero fill for the single headline action (Claim / Verify). */
    val accent: Boolean = false,
)
