package network.erth.wallet.ui.onboarding

import android.app.Application
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import network.erth.wallet.ui.theme.EarthAccent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.compose.viewModel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import network.erth.wallet.R
import network.erth.wallet.ui.designsystem.component.EarthButton
import network.erth.wallet.ui.designsystem.component.EarthButtonDefaults
import network.erth.wallet.ui.designsystem.theme.colors.EarthColors
import network.erth.wallet.ui.designsystem.theme.typography.EarthTypography
import network.erth.wallet.ui.theme.EarthTheme
import network.erth.wallet.ui.unlock.SetPinScreen
import network.erth.wallet.ui.wallet.WalletsViewModel
import network.erth.wallet.wallet.BiometricVault
import network.erth.wallet.wallet.SecureWalletManager
import network.erth.wallet.wallet.SessionManager
import network.erth.wallet.wallet.UnlockAttempts
import network.erth.wallet.wallet.UnlockMethod

/**
 * First run: choose a PIN, then make a wallet.
 *
 * Without it a fresh install would open onto the PIN screen, and with no
 * wallet sealed no PIN could work — three attempts, then a lockout, and no
 * way to reach the wallet screens behind the same gate.
 *
 * The wallet screens are the app's own create and import screens, not
 * first-run copies of them that could drift.
 */
class OnboardingViewModel(app: Application) : AndroidViewModel(app) {

    /** Nothing sealed, so nothing can be unlocked and nothing can be created. */
    private val _needsPin = MutableStateFlow(!hasPin())
    val needsPin: StateFlow<Boolean> = _needsPin.asStateFlow()

    /**
     * A session is open but holds no wallet.
     *
     * Reachable if someone sets a PIN and leaves before creating a wallet.
     * Without this they would land on an empty wallet tab with the way to fix
     * it buried in settings.
     */
    private val _needsWallet = MutableStateFlow(false)
    val needsWallet: StateFlow<Boolean> = _needsWallet.asStateFlow()

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error.asStateFlow()

    // The blob, not a stored PIN verifier: its presence says a secret exists
    // without saying anything about what the secret is. An install from before
    // this that set a PIN but never made a wallet has no blob, and comes back
    // through setup — it has nothing to lose.
    private fun hasPin(): Boolean =
        runCatching { SessionManager.hasSealedStorage(getApplication()) }.getOrDefault(false)

    /**
     * Open a session with the sealing secret, then seal the empty wallet under it.
     *
     * The secret is whatever [UnlockMethod] says it is — the PIN, a random
     * value held behind the biometric prompt, or the two folded together. This
     * function does not know or care which, and that is deliberate: the wallet
     * is sealed by one secret however it was assembled, so there is one path
     * that seals it.
     *
     * The order is forced and it is also the safe one. seal needs a session,
     * and startSession works with nothing stored, which is exactly the
     * first-run case. Sealing last also means the blob — which is what says a
     * PIN is set — only exists once a session can actually be opened with it,
     * so an interrupted setup comes back here rather than to a gate guarding
     * nothing.
     */
    fun finishSetup(method: UnlockMethod, secret: String, stagedSlot: String?) {
        viewModelScope.launch {
            val ctx = getApplication<Application>()
            val ok = withContext(Dispatchers.IO) {
                runCatching {
                    SessionManager.startSession(ctx, secret)
                    SessionManager.seal(ctx)
                }.isSuccess
            }
            if (!ok) {
                // The staged slot is not live yet, so throwing it away costs
                // nothing and leaves no key behind for a secret in use.
                stagedSlot?.let { BiometricVault.discard(ctx, it) }
                _error.value = "Could not finish setup. Try again."
                return@launch
            }
            stagedSlot?.let { BiometricVault.commit(ctx, it) }
            UnlockMethod.set(ctx, method)
            // Anyone who met the broken build burned attempts against a PIN
            // that could not exist, and may be sitting in a lockout for it.
            UnlockAttempts.recordSuccess(ctx)
            _error.value = null
            _needsPin.value = false
            _needsWallet.value = true
        }
    }

    fun reportError(message: String) {
        _error.value = message
    }

    /** Called once a session is open, to catch the no-wallet state. */
    fun checkWallets() {
        viewModelScope.launch {
            val ctx = getApplication<Application>()
            val count = withContext(Dispatchers.IO) {
                runCatching { SecureWalletManager.getWalletCount() }.getOrDefault(0)
            }
            _needsWallet.value = count == 0
        }
    }

    /** Re-read whether anything is sealed: deleting the last wallet erases it. */
    fun recheckSetup() {
        _needsPin.value = !hasPin()
    }

    fun walletReady() {
        _needsWallet.value = false
    }
}

/**
 * Edge-to-edge chrome for the screens that come before the app.
 *
 * Inside [EarthApp] the status bar is absorbed by the top bar, which consumes
 * the top inset itself. These screens have no top bar and the window is
 * edge-to-edge, so without this they draw under the clock and the camera
 * cutout — which is exactly what the first line of the recovery phrase did.
 *
 * The background is on the outer box rather than the inset content, so the
 * strip behind the status bar is painted too instead of showing through.
 */
@Composable
fun PreAppScreen(content: @Composable (Modifier) -> Unit) {
    Box(
        Modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary),
    ) {
        content(
            Modifier.windowInsetsPadding(
                WindowInsets.systemBars.union(WindowInsets.displayCutout),
            ),
        )
    }
}

/**
 * The wallet step of first run: create or import, on the existing screens.
 */
@Composable
fun FirstWalletFlow(
    onReady: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val wallets: WalletsViewModel = viewModel()
    val draftMnemonic by wallets.draftMnemonic.collectAsStateWithLifecycle()
    val error by wallets.error.collectAsStateWithLifecycle()

    var choice by remember { mutableStateOf<Choice?>(null) }

    when (choice) {
        null -> FirstWalletChoice(
            onCreate = {
                wallets.beginCreate()
                choice = Choice.Create
            },
            onImport = {
                wallets.clearError()
                choice = Choice.Import
            },
            modifier = modifier,
        )

        Choice.Create -> {
            androidx.compose.runtime.DisposableEffect(Unit) { onDispose { wallets.clearDraft() } }
            CreateWalletScreen(
                mnemonic = draftMnemonic,
                onConfirm = { name -> wallets.confirmCreate(name) { onReady() } },
                modifier = modifier,
            )
        }

        Choice.Import -> ImportWalletScreen(
            error = error,
            onImport = { name, phrase -> wallets.import(name, phrase) { onReady() } },
            modifier = modifier,
        )
    }
}

private enum class Choice { Create, Import }

/**
 * Create or restore, before anything else exists.
 *
 * Restore is given equal weight rather than hidden behind "advanced": the
 * people most likely to arrive here with a phrase in hand are the ones
 * reinstalling after losing a device, and burying it is how a wallet loses
 * somebody's funds.
 */
@Composable
private fun FirstWalletChoice(
    onCreate: () -> Unit,
    onImport: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val dimens = EarthTheme.dimens
    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .padding(horizontal = dimens.gutter),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.weight(1f))

        Box(contentAlignment = Alignment.Center) {
            Canvas(Modifier.size(164.dp)) {
                drawCircle(color = Color(0x1800822D), style = Stroke(width = 1.dp.toPx()))
                drawCircle(color = Color(0x100B1610), radius = size.minDimension * 0.37f, style = Stroke(width = 1.dp.toPx()))
            }
            Box(
                Modifier
                    .size(96.dp)
                    .background(EarthAccent.surface, CircleShape)
                    .border(1.dp, EarthColors.Surfaces.strokePrimary, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                Image(
                    modifier = Modifier.size(64.dp),
                    painter = painterResource(R.drawable.logo),
                    contentDescription = null,
                )
            }
        }
        Spacer(Modifier.height(dimens.space24))
        Text(
            text = "Earth Wallet",
            style = EarthTypography.header5,
            color = EarthColors.Text.textPrimary,
        )
        Spacer(Modifier.height(dimens.space8))
        Text(
            text = "People are private; power and public money are public. Create a new self-custody wallet or restore from your recovery phrase.",
            style = EarthTypography.textSm,
            color = EarthColors.Text.textTertiary,
            textAlign = TextAlign.Center,
        )

        Spacer(Modifier.weight(1f))

        EarthButton(
            onClick = onCreate,
            text = "Create a new wallet",
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(dimens.space12))
        EarthButton(
            onClick = onImport,
            text = "I have a recovery phrase",
            colors = EarthButtonDefaults.secondaryColors(),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(dimens.space32))
    }
}


/**
 * Deciding how this wallet will be opened, and setting that up.
 *
 * One flow rather than a settings toggle bolted onto a PIN screen, because the
 * choice changes what the wallet is encrypted with — it is not a preference
 * about which prompt appears. Picking biometrics here means the wallet's
 * sealing secret is 32 random bytes the secure hardware will only release to a
 * finger or a face; picking both means neither that nor the PIN opens it alone.
 */
@Composable
fun UnlockSetupFlow(
    error: String?,
    /**
     * The chosen method, the secret to seal with, and the slot the biometric
     * half was staged in — which the caller commits once, and only if, the
     * seal actually lands.
     */
    onDone: (UnlockMethod, String, String?) -> Unit,
    onFailed: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val activity = context as? FragmentActivity
    val biometricsUsable = remember(context) { BiometricVault.isAvailable(context) && activity != null }

    var method by remember { mutableStateOf<UnlockMethod?>(null) }

    // Enrolment raises the prompt, so it is a side effect of arriving at the
    // step rather than something behind another button — there is nothing left
    // to ask by that point.
    fun enroll(chosen: UnlockMethod, pin: String?) {
        val host = activity ?: return onFailed("Biometrics are not available here.")
        val half = UnlockMethod.generatedSecret()
        BiometricVault.stage(host, half) { slot ->
            if (slot == null) {
                onFailed("Could not set up biometric unlock. Choose another way in.")
                method = null
                return@stage
            }
            onDone(chosen, if (pin == null) half else UnlockMethod.combine(pin, half), slot)
        }
    }

    when (method) {
        // BIOMETRIC too: while its prompt is up the OS draws over this, and if
        // the setup then fails the choices have to work again, not dead-end.
        null, UnlockMethod.BIOMETRIC -> ChooseUnlockMethod(
            biometricsUsable = biometricsUsable,
            error = error,
            onChoose = { chosen ->
                method = chosen
                // Nothing more to ask for a biometric-only wallet, so it is set
                // up the moment it is chosen.
                if (chosen == UnlockMethod.BIOMETRIC) enroll(chosen, null)
            },
            modifier = modifier,
        )

        UnlockMethod.PIN -> SetPinScreen(
            error = error,
            onChosen = { pin -> onDone(UnlockMethod.PIN, pin, null) },
            modifier = modifier,
        )

        UnlockMethod.BOTH -> SetPinScreen(
            error = error,
            onChosen = { pin -> enroll(UnlockMethod.BOTH, pin) },
            modifier = modifier,
        )

    }
}

@Composable
private fun ChooseUnlockMethod(
    biometricsUsable: Boolean,
    error: String?,
    onChoose: (UnlockMethod) -> Unit,
    modifier: Modifier = Modifier,
) {
    val dimens = EarthTheme.dimens
    Column(
        modifier
            .fillMaxSize()
            .background(EarthColors.Surfaces.bgPrimary)
            .padding(horizontal = dimens.gutter),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.weight(1f))

        Image(
            modifier = Modifier.size(88.dp),
            painter = painterResource(R.drawable.logo),
            contentDescription = null,
        )
        Spacer(Modifier.height(dimens.space24))
        Text(
            text = "How will you unlock?",
            style = EarthTypography.header5,
            color = EarthColors.Text.textPrimary,
        )
        Spacer(Modifier.height(dimens.space4))
        Text(
            text = error ?: "This encrypts your wallet on this device. There is no way to reset it.",
            style = EarthTypography.textSm,
            color = if (error != null) {
                EarthColors.Utility.ErrorRed.utilityError700
            } else {
                EarthColors.Text.textTertiary
            },
            textAlign = TextAlign.Center,
        )

        Spacer(Modifier.height(dimens.space24))

        MethodOption(
            title = "PIN",
            detail = "Four digits, typed every time.",
            enabled = true,
            onClick = { onChoose(UnlockMethod.PIN) },
        )
        Spacer(Modifier.height(dimens.space12))
        MethodOption(
            title = "Biometrics",
            detail = if (biometricsUsable) {
                "Your fingerprint or face. Nothing to remember."
            } else {
                "Not set up on this device."
            },
            enabled = biometricsUsable,
            onClick = { onChoose(UnlockMethod.BIOMETRIC) },
        )
        Spacer(Modifier.height(dimens.space12))
        MethodOption(
            title = "Both",
            detail = if (biometricsUsable) {
                "PIN and biometrics together. Neither one opens the wallet alone."
            } else {
                "Needs biometrics set up on this device."
            },
            enabled = biometricsUsable,
            onClick = { onChoose(UnlockMethod.BOTH) },
        )

        Spacer(Modifier.weight(1f))
        Text(
            text = "Adding a new fingerprint or face later clears biometric unlock. " +
                "Your recovery phrase always gets you back in.",
            style = EarthTypography.textXs,
            color = EarthColors.Text.textTertiary,
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(dimens.space32))
    }
}

@Composable
private fun MethodOption(
    title: String,
    detail: String,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val dimens = EarthTheme.dimens
    Column(
        Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .border(1.dp, EarthColors.Surfaces.strokeSecondary, RoundedCornerShape(12.dp))
            .background(EarthColors.Surfaces.bgSecondary)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(dimens.space16),
    ) {
        Text(
            text = title,
            style = EarthTypography.textLg,
            color = if (enabled) EarthColors.Text.textPrimary else EarthColors.Text.textTertiary,
        )
        Spacer(Modifier.height(dimens.space4))
        Text(
            text = detail,
            style = EarthTypography.textSm,
            color = EarthColors.Text.textTertiary,
        )
    }
}
