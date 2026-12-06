package network.erth.wallet.ui.designsystem.component

import androidx.annotation.DrawableRes
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.Image
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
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

/**
 * Cash App-style full-capsule action pill: zero borders, bold label, crisp fill.
 */
@Suppress("MagicNumber")
@Composable
fun EarthBigIconButton(
    state: BigIconButtonState,
    modifier: Modifier = Modifier,
) {
    val interactionSource = remember { MutableInteractionSource() }
    val isPressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (isPressed) 0.97f else 1f,
        animationSpec = spring(stiffness = 650f),
        label = "pillScale",
    )

    val containerColor = when {
        !state.isEnabled -> EarthColors.Surfaces.bgSecondary
        state.accent -> EarthAccent.green
        state.dark -> EarthColors.Text.textPrimary
        else -> EarthColors.Surfaces.bgSecondary
    }
    val contentColor = when {
        !state.isEnabled -> EarthColors.Text.textDisabled
        state.accent -> Color.White
        state.dark -> EarthColors.Surfaces.bgPrimary
        else -> EarthColors.Text.textPrimary
    }

    Surface(
        modifier = modifier.height(state.height).scale(scale),
        onClick = state.onClick,
        enabled = state.isEnabled,
        color = containerColor,
        shape = RoundedCornerShape(999.dp),
        interactionSource = interactionSource,
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 16.dp),
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (state.icon != null) {
                Image(
                    modifier = Modifier.size(if (state.tint) 18.dp else 20.dp),
                    painter = painterResource(state.icon),
                    colorFilter = if (state.tint) ColorFilter.tint(contentColor) else null,
                    contentDescription = state.text.getValue(),
                )
                Spacer(Modifier.width(7.dp))
            }
            network.erth.wallet.ui.components.FigureText(
                text = state.text.getValue(),
                style = EarthTypography.textMd,
                fontWeight = FontWeight.SemiBold,
                color = contentColor,
                maxLines = 1,
                overflow = TextOverflow.Clip,
            )
        }
    }
}

data class BigIconButtonState(
    val text: StringResource,
    @param:DrawableRes val icon: Int? = null,
    val onClick: () -> Unit,
    val isEnabled: Boolean = true,
    val tint: Boolean = true,
    val accent: Boolean = false,
    val dark: Boolean = false,
    val height: androidx.compose.ui.unit.Dp = 50.dp,
)
