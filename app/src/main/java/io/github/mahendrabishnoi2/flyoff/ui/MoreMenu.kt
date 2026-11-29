package io.github.mahendrabishnoi2.flyoff.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.mahendrabishnoi2.flyoff.R
import io.github.mahendrabishnoi2.flyoff.ui.theme.ThemeChoice
import io.github.mahendrabishnoi2.flyoff.ui.theme.ThemeSettings

/**
 * The main screen's "More options" button and its menu: the things used rarely, so they don't
 * crowd the map. Tonal, so it shows on any map colour.
 */
@Composable
fun MoreMenu(onOpenCredits: () -> Unit, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    var themeOpen by rememberSaveable { mutableStateOf(false) }
    Box(modifier) {
        FilledTonalIconButton(onClick = { open = true }) {
            Icon(painterResource(R.drawable.ic_more), contentDescription = stringResource(R.string.more_options))
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(
                text = { Text(stringResource(R.string.map_theme)) },
                onClick = {
                    open = false
                    themeOpen = true
                },
            )
            DropdownMenuItem(
                text = { Text(stringResource(R.string.credits_title)) },
                onClick = {
                    open = false
                    onOpenCredits()
                },
            )
        }
    }
    if (themeOpen) {
        val choice by ThemeSettings.choice.collectAsStateWithLifecycle()
        ThemeDialog(
            choice = choice,
            onChoose = {
                ThemeSettings.set(context, it)
                themeOpen = false
            },
            onDismiss = { themeOpen = false },
        )
    }
}

/** "Map theme: System / Light / Dark". A choice applies at once and closes the dialog. */
@Composable
private fun ThemeDialog(choice: ThemeChoice, onChoose: (ThemeChoice) -> Unit, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.map_theme)) },
        text = {
            Column(Modifier.selectableGroup()) {
                for (option in ThemeChoice.entries) {
                    val (label, detail) = when (option) {
                        ThemeChoice.SYSTEM -> R.string.map_theme_system to R.string.map_theme_system_detail
                        ThemeChoice.LIGHT -> R.string.map_theme_light to null
                        ThemeChoice.DARK -> R.string.map_theme_dark to R.string.map_theme_dark_detail
                    }
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 56.dp)
                            .selectable(selected = option == choice, role = Role.RadioButton, onClick = { onChoose(option) }),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                    ) {
                        // The row takes the tap and is read as one radio button.
                        RadioButton(selected = option == choice, onClick = null)
                        Column(Modifier.padding(vertical = 8.dp)) {
                            Text(stringResource(label), style = MaterialTheme.typography.bodyLarge)
                            if (detail != null) {
                                Text(
                                    stringResource(detail),
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        },
    )
}
