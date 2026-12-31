package com.getstag.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.CreateHouseholdInvitation
import com.getstag.app.data.HouseholdRoles
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import kotlinx.coroutines.launch

private enum class HouseholdMode { Create, Join }
private enum class DeleteStep { ConfirmDelete, ConfirmEverything, Failed }

/**
 * Signed in with no household: the account is pending until it
 * creates or joins one. Segmented Create Household | Join Household
 * with deliberately distinct code labels — "Invitation Code from
 * STAGE" (invite-only creation) vs "Invite Code from Household
 * Owner" (joining is free) — so the two codes are never confused.
 * Sign Out and Delete Account (two confirms) are always available
 * here; a pending account is never stranded.
 */
@Composable
fun HouseholdScreen(
    client: SupabaseClient,
    onHouseholdReady: (householdId: String, role: String) -> Unit,
) {
    var mode by remember { mutableStateOf(HouseholdMode.Create) }
    var deleteStep by remember { mutableStateOf<DeleteStep?>(null) }
    var deleting by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val email = client.currentUser?.email

    fun confirmDeleteAccount() {
        if (deleting) return
        deleteStep = null
        deleting = true
        scope.launch {
            try {
                client.deleteAccount()
                // Session is cleared; StageApp falls back to sign-in.
            } catch (_: Exception) {
                deleting = false
                deleteStep = DeleteStep.Failed
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .widthIn(max = 560.dp),
        ) {
            Text(
                text = "S.T.A.G.E.",
                fontSize = 40.sp,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.primary,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(24.dp))

            StageCard {
                Text(
                    text = "Your Household",
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "Your account is pending until you create or join a household.",
                    fontSize = 15.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(16.dp))
                StageSegmentedTabs(
                    options = listOf("Create Household", "Join Household"),
                    selectedIndex = if (mode == HouseholdMode.Create) 0 else 1,
                    onSelect = { index ->
                        mode = if (index == 0) HouseholdMode.Create else HouseholdMode.Join
                    },
                )
                Spacer(Modifier.height(16.dp))
                when (mode) {
                    HouseholdMode.Create -> CreateHouseholdPanel(
                        client = client,
                        onCreated = { householdId ->
                            onHouseholdReady(householdId, HouseholdRoles.ADMIN)
                        },
                    )
                    HouseholdMode.Join -> JoinHouseholdPanel(
                        client = client,
                        onJoined = { householdId ->
                            onHouseholdReady(householdId, HouseholdRoles.MEMBER)
                        },
                    )
                }
            }

            Spacer(Modifier.height(20.dp))
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
            Spacer(Modifier.height(16.dp))
            if (!email.isNullOrEmpty()) {
                Text(
                    text = "Signed in as $email",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    textAlign = TextAlign.Center,
                    modifier = Modifier.fillMaxWidth(),
                )
                Spacer(Modifier.height(12.dp))
            }
            // Sign Out is the soft-red treatment; Delete Account is
            // solid red — adjacent buttons never share a colour.
            StageSignOutButton(
                text = "Sign Out",
                enabled = !deleting,
                onClick = { scope.launch { client.signOut() } },
            )
            Spacer(Modifier.height(12.dp))
            StageDangerButton(
                text = if (deleting) "Deleting…" else "Delete Account",
                busy = deleting,
                onClick = { deleteStep = DeleteStep.ConfirmDelete },
            )
            Spacer(Modifier.height(20.dp))
            Text(
                text = "Spend · Track · Give Easily",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }

    // Two confirms before anything is deleted. In each dialog the
    // two buttons are different colours: grey/outline Cancel vs
    // solid-red destructive.
    when (deleteStep) {
        DeleteStep.ConfirmDelete -> AlertDialog(
            onDismissRequest = { deleteStep = null },
            title = { Text("Delete Account") },
            text = {
                Text(
                    "Delete your account? You have not created or joined a " +
                        "household yet. This cannot be undone.",
                )
            },
            confirmButton = {
                DialogDangerButton(
                    text = "Delete Account",
                    onClick = { deleteStep = DeleteStep.ConfirmEverything },
                )
            },
            dismissButton = {
                DialogCancelButton(
                    text = "Cancel",
                    onClick = { deleteStep = null },
                )
            },
        )
        DeleteStep.ConfirmEverything -> AlertDialog(
            onDismissRequest = { deleteStep = null },
            title = { Text("Delete Everything?") },
            text = {
                Text("This permanently deletes your account. Are you sure?")
            },
            confirmButton = {
                DialogDangerButton(
                    text = "Delete Everything",
                    onClick = { confirmDeleteAccount() },
                )
            },
            dismissButton = {
                DialogCancelButton(
                    text = "Cancel",
                    onClick = { deleteStep = null },
                )
            },
        )
        DeleteStep.Failed -> AlertDialog(
            onDismissRequest = { deleteStep = null },
            title = { Text("Could Not Delete Account") },
            text = {
                Text("Could not delete your account. Nothing was deleted — try again.")
            },
            confirmButton = {
                DialogPrimaryButton(
                    text = "Close",
                    onClick = { deleteStep = null },
                )
            },
        )
        null -> Unit
    }
}

@Composable
private fun CreateHouseholdPanel(
    client: SupabaseClient,
    onCreated: (householdId: String) -> Unit,
) {
    var householdName by remember { mutableStateOf("") }
    var invitationCode by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun create() {
        val name = householdName.trim()
        if (name.isEmpty()) {
            error = "Enter a household name."
            return
        }
        // Invite-only creation: an empty code is a clear local
        // message before any call, never a generic failure.
        CreateHouseholdInvitation.validationError(invitationCode)?.let {
            error = it
            return
        }
        busy = true
        error = null
        scope.launch {
            try {
                val householdId = client.rpcs.createHousehold(name, invitationCode)
                syncDisplayNameBestEffort(client)
                onCreated(householdId)
            } catch (e: Exception) {
                // The server's plain invitation-code sentences show
                // exactly; anything unknown stays generic.
                error = CreateHouseholdInvitation.displayMessageFor(e)
            } finally {
                busy = false
            }
        }
    }

    Column {
        Text(
            text = CreateHouseholdInvitation.INVITE_ONLY_LINE,
            fontSize = 15.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(14.dp))
        StageFormField(
            label = "Household Name",
            value = householdName,
            onValueChange = {
                householdName = it.take(80)
                error = null
            },
            placeholder = "Household",
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Words,
                imeAction = ImeAction.Next,
            ),
        )
        Spacer(Modifier.height(14.dp))
        StageFormField(
            label = "Invitation Code from STAGE",
            value = invitationCode,
            onValueChange = {
                invitationCode = it
                error = null
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Done,
            ),
        )
        error?.let { text ->
            Spacer(Modifier.height(14.dp))
            StageErrorBox(text) { error = null }
        }
        Spacer(Modifier.height(18.dp))
        DialogPrimaryButton(
            text = if (busy) "Creating…" else "Create Household",
            busy = busy,
            onClick = { create() },
        )
    }
}

@Composable
private fun JoinHouseholdPanel(
    client: SupabaseClient,
    onJoined: (householdId: String) -> Unit,
) {
    var joinCode by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun join() {
        val code = joinCode.trim()
        if (code.isEmpty()) {
            error = "Enter the invite code from the household owner."
            return
        }
        if (!client.isSignedIn) {
            error = "Sign in first."
            return
        }
        busy = true
        error = null
        scope.launch {
            try {
                // Null (not an error) for an invalid code — the
                // function returns NULL and logs the attempt instead
                // of raising, so the log survives.
                val householdId = client.rpcs.joinHouseholdByCode(code)
                if (householdId == null) {
                    error = "Join failed. Check the invite code and try again, " +
                        "or ask the household owner to share it again from Settings."
                } else {
                    syncDisplayNameBestEffort(client)
                    onJoined(householdId)
                }
            } catch (e: StageException.RateLimited) {
                error = "Too many failed attempts. Try again later."
            } catch (e: Exception) {
                error = stageErrorMessage(e)
            } finally {
                busy = false
            }
        }
    }

    Column {
        Text(
            text = "Join an existing household. Ask the household owner for " +
                "their invite code. Joining is free.",
            fontSize = 15.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(14.dp))
        StageFormField(
            label = "Invite Code from Household Owner",
            value = joinCode,
            onValueChange = {
                joinCode = it
                error = null
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Characters,
                autoCorrectEnabled = false,
                imeAction = ImeAction.Done,
            ),
        )
        error?.let { text ->
            Spacer(Modifier.height(14.dp))
            StageErrorBox(text) { error = null }
        }
        Spacer(Modifier.height(18.dp))
        DialogPrimaryButton(
            text = if (busy) "Joining…" else "Join Household",
            busy = busy,
            onClick = { join() },
        )
    }
}

/** Keep the member list name in step with the account name. Best effort. */
private suspend fun syncDisplayNameBestEffort(client: SupabaseClient) {
    val name = client.currentUser?.displayName?.trim()?.takeIf { it.isNotEmpty() }
        ?: return
    try {
        client.rpcs.syncMyDisplayName(name)
    } catch (_: Exception) {
        // Joining/creating already succeeded; a name sync failure
        // must never surface as a household failure.
    }
}

/** Compact dialog buttons (52dp tall, not full-width). Cancel is the
 *  outline treatment and the destructive action solid red, so the
 *  two options in a popup are always different colours. */
@Composable
private fun DialogDangerButton(text: String, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        shape = StageCornerShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = androidx.compose.ui.graphics.Color(0xFFDC2626),
            contentColor = androidx.compose.ui.graphics.Color.White,
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = Modifier.height(52.dp),
    ) {
        Text(text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun DialogCancelButton(text: String, onClick: () -> Unit) {
    OutlinedButton(
        onClick = onClick,
        shape = StageCornerShape,
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = Modifier.height(52.dp),
    ) {
        Text(text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun DialogPrimaryButton(text: String, onClick: () -> Unit) {
    Button(
        onClick = onClick,
        shape = StageCornerShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = com.getstag.app.ui.theme.StageBrandBlue,
            contentColor = androidx.compose.ui.graphics.Color.White,
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = Modifier.height(52.dp),
    ) {
        Text(text, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}
