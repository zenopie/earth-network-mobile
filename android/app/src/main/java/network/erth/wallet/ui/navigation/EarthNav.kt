package network.erth.wallet.ui.navigation

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.snapshots.SnapshotStateList

/**
 * Every place the app can be.
 *
 * A sealed interface rather than strings: a destination that carries an
 * argument carries it as a field, so a typo is a compile error instead of a
 * blank screen. Zodl reaches for navigation-compose here, but that library
 * earns its keep on deep links and argument encoding, and this app has neither
 * yet — what it does need is a back stack, which is fifteen lines.
 */
sealed interface EarthRoute {

    /**
     * The tabs.
     *
     * Two axes, not one: what this wallet holds, and what the protocol does.
     * Wallet and Earn are yours — a balance, a stake, rewards accruing. Swap and
     * Govern are the chain's, and you visit them to act on it rather than to
     * check on yourself.
     *
     * Four, not five. A tab has to be somewhere you return to; the explorer is
     * somewhere you go once to answer a question, so it sits in settings and
     * the remaining four each get more room in the bar.
     */
    sealed interface Tab : EarthRoute {
        val label: String
    }

    data object Wallet : Tab {
        override val label = "Wallet"
    }

    data object Earn : Tab {
        override val label = "Earn"
    }

    /** Proposals in both chambers, and the two allocation streams. */
    data object Govern : Tab {
        override val label = "Govern"
    }

    /** In-wallet Earth ecosystem web apps & window.earth browser. */
    data object Apps : Tab {
        override val label = "Apps"
    }


    // Pushed on top of a tab.
    data object Swap : EarthRoute
    data object Send : EarthRoute
    data object Receive : EarthRoute
    data object Activity : EarthRoute
    data object Settings : EarthRoute
    data object ViewingKeys : EarthRoute
    data object Connections : EarthRoute
    data object About : EarthRoute
    data object Security : EarthRoute
    data object Notifications : EarthRoute
    /** Which node the wallet queries and broadcasts through. */
    data object Network : EarthRoute
    /**
     * The chain's own state: blocks, validators, how many humans.
     *
     * Not a tab. It answers questions about the network rather than about this
     * wallet, and a permanent slot in the bar suggested it was somewhere you
     * come back to — which, next to a balance and a stake, it is not.
     */
    data object Explore : EarthRoute

    /** One allocation stream's charts: where it goes, and where you asked. */
    data class Stream(val human: Boolean) : EarthRoute

    /** Chain proposals — the SDK's governance, not the streams. */
    data object Proposals : EarthRoute

    /** One proposal in full, and where it is voted on. */
    data class ProposalDetail(val id: Long) : EarthRoute

    data object Personhood : EarthRoute


    /** Shielded notes per asset, and merging small ones. */
    data object Notes : EarthRoute

    /** This identity's handle: claim, renew, change, release. */
    data object Handle : EarthRoute

    /** A voluntary switch of identity to another wallet, moving the handle and caretaker vote first. */
    data object SwitchIdentity : EarthRoute
    data object Wallets : EarthRoute
    data object CreateWallet : EarthRoute
    data object ImportWallet : EarthRoute
    data object DeleteWallet : EarthRoute
    /** List a new Caretaker option. */
    data object AddCaretakerOption : EarthRoute

    data class TransactionDetail(val txHash: String) : EarthRoute
}

/** The tabs, in bar order. */
val EARTH_TABS = listOf(
    EarthRoute.Wallet,
    EarthRoute.Earn,
    EarthRoute.Govern,
    EarthRoute.Apps,
)

/**
 * The back stack.
 *
 * Each tab keeps its own stack, so leaving a tab mid-way through something and
 * coming back returns you to where you were rather than to the tab's root.
 * Back within a tab pops that tab; back at a tab's root leaves the app rather
 * than walking the tab history, because tab order is not history.
 */
@Stable
class EarthNavController(initial: EarthRoute.Tab) {

    private val stacks: Map<EarthRoute.Tab, SnapshotStateList<EarthRoute>> =
        EARTH_TABS.associateWith { mutableStateListOf<EarthRoute>(it) }

    private val selected = mutableStateListOf(initial)

    val currentTab: EarthRoute.Tab get() = selected.first() as EarthRoute.Tab

    private val stack: SnapshotStateList<EarthRoute> get() = stacks.getValue(currentTab)

    val current: EarthRoute get() = stack.last()

    val canGoBack: Boolean get() = stack.size > 1

    fun push(route: EarthRoute) {
        if (stack.last() != route) stack.add(route)
    }

    fun selectTab(tab: EarthRoute.Tab) {
        // Tapping the tab you are already on returns it to its root — the
        // standard escape hatch out of a screen you pushed and want out of.
        if (tab == currentTab) {
            popToRoot()
            return
        }
        selected[0] = tab
    }

    /** Returns false when there was nothing to pop, so the caller can let the system handle back. */
    fun pop(): Boolean {
        if (!canGoBack) return false
        stack.removeAt(stack.lastIndex)
        return true
    }

    fun popToRoot() {
        while (stack.size > 1) stack.removeAt(stack.lastIndex)
    }
}

@Composable
fun rememberEarthNavController(initial: EarthRoute.Tab = EarthRoute.Wallet): EarthNavController {
    val controller = remember { EarthNavController(initial) }
    BackHandler(enabled = controller.canGoBack) { controller.pop() }
    return controller
}
