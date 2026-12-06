/*
 * Vendored from Zodl (https://github.com/zodl-inc/zodl-android)
 * Copyright (c) 2024 Electric Coin Company. Licensed under the MIT License.
 *
 * Adapted for Earth: elevated pure-white cards with crisp hairline borders
 * sitting cleanly over the warm porcelain screen canvas.
 */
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

@Composable
fun EarthCard(
    modifier: Modifier = Modifier,
    borderColor: Color = Color.Unspecified,
    colors: CardColors =
        CardDefaults.cardColors(
            containerColor = EarthColors.Surfaces.bgSecondary,
            contentColor = EarthColors.Text.textTertiary
        ),
    contentPadding: PaddingValues = PaddingValues(20.dp),
    content: @Composable ColumnScope.() -> Unit,
) {
    val resolvedBorder = if (borderColor.isSpecified) borderColor else EarthColors.Surfaces.strokePrimary
    Card(
        modifier = modifier,
        shape = RoundedCornerShape(18.dp),
        colors = colors,
        border = BorderStroke(1.dp, resolvedBorder),
    ) {
        Column(
            Modifier.padding(contentPadding)
        ) {
            content()
        }
    }
}
