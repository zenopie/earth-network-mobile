package network.erth.wallet.ui.govern

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import network.erth.wallet.ui.components.EarthLabel
import network.erth.wallet.ui.components.EarthSheet
import network.erth.wallet.ui.components.PillButton
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthAccent
import network.erth.wallet.ui.theme.EarthTheme
import kotlin.math.roundToLong

/**
 * Set a stream's split using 1%-step sliders (`0..100`) totaling 100%.
 * Mirrors iOS `AllocationEditSheet.swift`.
 */
@Composable
fun AllocationEditSheet(
    title: String,
    stream: StreamUiState,
    onConfirm: (Map<Long, Long>) -> Unit,
    onDismiss: () -> Unit,
) {
    val dimens = EarthTheme.dimens
    val liveOptions = remember(stream.options) { stream.options.filter { !it.removed } }
    val weights = remember(stream) {
        mutableStateMapOf<Long, Long>().apply {
            liveOptions.forEach { put(it.id, stream.mine[it.id] ?: 0L) }
        }
    }

    val assigned = weights.values.sum()

    EarthSheet(onDismiss = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState()),
        ) {
            Text(
                text = title,
                style = EarthTypography.header5,
                color = EarthColors.Text.textPrimary,
            )
            Spacer(Modifier.height(dimens.space16))

            liveOptions.forEach { option ->
                val value = weights[option.id] ?: 0L
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = dimens.space4),
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(
                                text = option.name,
                                style = EarthTypography.textMd,
                                color = EarthColors.Text.textPrimary,
                                maxLines = 3,
                            )
                            Text(
                                text = option.source,
                                style = EarthTypography.textXs,
                                color = EarthColors.Text.textTertiary,
                            )
                        }
                        Text(
                            text = "$value%",
                            style = EarthTypography.textMd,
                            fontWeight = FontWeight.SemiBold,
                            color = EarthColors.Text.textPrimary,
                        )
                    }
                    Slider(
                        value = value.toFloat(),
                        onValueChange = { weights[option.id] = it.roundToLong().coerceIn(0L, 100L) },
                        valueRange = 0f..100f,
                        steps = 99,
                        colors = SliderDefaults.colors(
                            thumbColor = EarthAccent.green,
                            activeTrackColor = EarthAccent.green,
                            inactiveTrackColor = EarthColors.Surfaces.bgTertiary,
                            activeTickColor = EarthAccent.green,
                            inactiveTickColor = EarthColors.Surfaces.bgTertiary,
                        ),
                    )
                }
            }

            Spacer(Modifier.height(dimens.space8))
            Row(
                Modifier.fillMaxWidth().padding(vertical = dimens.space8),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EarthLabel("Total", modifier = Modifier.weight(1f))
                Text(
                    text = "$assigned%",
                    style = EarthTypography.textMd,
                    fontWeight = FontWeight.SemiBold,
                    color = if (assigned == 100L) EarthAccent.ink else EarthColors.Text.textError,
                )
            }
            Spacer(Modifier.height(dimens.space16))
            PillButton("Review", enabled = assigned == 100L) {
                onConfirm(weights.filterValues { it > 0L }.toMap())
            }
            Spacer(Modifier.height(dimens.space16))
        }
    }
}
