package app.ezpztac.workspace

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import app.ezpztac.data.MoveTo
import app.ezpztac.designsystem.EzpzIcons
import app.ezpztac.designsystem.EzpzTextField
import app.ezpztac.designsystem.PillButton
import app.ezpztac.designsystem.Tokens
import app.ezpztac.sync.MAX_NAME
import app.ezpztac.sync.cutToCharacters

/** A set a route of the open set can be moved into ([OpenSetUi.moveTargets]): [uuid], called [name], holding [summary] (`2 routes · 14 points`). */
data class MoveTargetUi(val uuid: String, val name: String, val summary: String)

/** What *Move to another set…* is offered with: the set the route leaves, the sets it can go to, and the name offered for a new one. */
internal class MoveOffer(val fromName: String, val targets: List<MoveTargetUi>, val newSetName: String)

/**
 * Where [routeName] goes (the web's `MoveRouteDialog`): another set that takes routes, or a new one named here. The dialog itself is only the window and *Cancel*;
 * what is asked is [MoveRouteContent], as the other dialogs here keep theirs, since a text field in a dialog window never settles under the test harness.
 */
@Composable
internal fun MoveRouteDialog(routeName: String, offer: MoveOffer, onMove: (MoveTo) -> Unit, onCancel: () -> Unit) {
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text("Move $routeName") },
        text = { MoveRouteContent(routeName, offer, onMove, Modifier.verticalScroll(rememberScrollState())) },
        confirmButton = {},
        dismissButton = { TextButton(onClick = onCancel) { Text("Cancel") } },
        containerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
    )
}

/**
 * The move's choices: each set the route can go to with what it holds, the first chosen, then *A new route set*, which asks its name (the web's suggestion, `ROUTES n`),
 * in capitals as the web names sets; a blank one is refused at the field. A set chosen that goes meanwhile (closed, taken out of the pack) gives way to the first left.
 */
@Composable
internal fun MoveRouteContent(routeName: String, offer: MoveOffer, onMove: (MoveTo) -> Unit, modifier: Modifier = Modifier) {
    var chosen by rememberSaveable { mutableStateOf(offer.targets.firstOrNull()?.uuid ?: NEW_SET) }
    var name by rememberSaveable { mutableStateOf(offer.newSetName) }
    var refused by rememberSaveable { mutableStateOf<String?>(null) }
    val choice = chosen.takeIf { it == NEW_SET || offer.targets.any { target -> target.uuid == it } } ?: offer.targets.firstOrNull()?.uuid ?: NEW_SET
    val submit: () -> Unit = {
        if (choice != NEW_SET) {
            onMove(MoveTo.Into(choice))
        } else {
            val typed = cutToCharacters(RouteSetNames.clean(name), MAX_NAME)
            if (typed.isEmpty()) refused = NAME_IT else onMove(MoveTo.New(typed))
        }
    }
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Tokens.Spacing.md.dp)) {
        Text("It leaves ${offer.fromName} and keeps its points, its plan and its colour.", style = MaterialTheme.typography.bodyMedium)
        Column(Modifier.fillMaxWidth().selectableGroup(), verticalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs.dp)) {
            Text("Where $routeName goes", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
            offer.targets.forEach { target -> RadioChoice(choice == target.uuid, target.name, target.summary) { chosen = target.uuid } }
            RadioChoice(choice == NEW_SET, "A new route set", "Made now, with this route in it.") { chosen = NEW_SET }
        }
        if (choice == NEW_SET) {
            EzpzTextField(
                name, { name = it; refused = null }, "Name of the new set", error = refused, capitalization = KeyboardCapitalization.Characters,
                imeAction = ImeAction.Done, onImeAction = submit,
            )
        }
        PillButton("Move", onClick = submit, icon = EzpzIcons.check, modifier = Modifier.fillMaxWidth())
    }
}

// The new set's answer, apart from every set's id (a record's uuid, a pack item's local id).
private const val NEW_SET = "\u0000new"

private const val NAME_IT = "Give the new set a name."
