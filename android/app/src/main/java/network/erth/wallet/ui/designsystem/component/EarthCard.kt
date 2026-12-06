package network.erth.wallet.ui.designsystem.component

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Card
import androidx.compose.material3.CardColors
import androidx.compose.material3.CardDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.isSpecified
import androidx.compose.ui.unit.dp
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors

/**
 * Borderless tonal surface card: soft gray fill directly on the clean white
 * canvas, zero 1px border clutter.
 */
@Composable
fun EarthCard(
    modifier: Modifier = Modifier,
    borderColor: Color = Color.Unspecified,
    colors: CardColors =
        CardDefaults.cardColors(
            containerColor = EarthColors.Surfaces.bgSecondary,
            contentColor = EarthColors.Text.textTertiary,
        ),
    contentPadding: PaddingValues = PaddingValues(20.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    Card(
        modifier = modifier,
        shape = RoundedCornerShape(20.dp),
        colors = colors,
        border = if (borderColor.isSpecified) BorderStroke(1.dp, borderColor) else null,
    ) {
        Column(Modifier.padding(contentPadding)) {
            content()
        }
    }
}
