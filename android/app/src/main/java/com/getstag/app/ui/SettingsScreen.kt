package com.getstag.app.ui

import android.app.Application
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.Household
import com.getstag.app.data.HouseholdRoles
import com.getstag.app.data.MemberListRow
import com.getstag.app.data.PlaidItemPublic
import com.getstag.app.data.PlaidSyncOutcome
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.ui.theme.StageBrandBlue
import com.plaid.link.FastOpenPlaidLink
import com.plaid.link.Plaid
import com.plaid.link.configuration.LinkTokenConfiguration
import com.plaid.link.result.LinkExit
import com.plaid.link.result.LinkSuccess
import kotlinx.coroutines.launch

@Composable
private fun SettingsPrimaryButton(
    text: String,
    enabled: Boolean = true,
    container: Color = StageBrandBlue,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = container,
            contentColor = Color.White,
        ),
        modifier = modifier.fillMaxWidth().height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun SettingsSecondaryButton(
    text: String,
    enabled: Boolean = true,
    contentColor: Color? = null,
    onClick: () -> Unit,
) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        colors = if (contentColor != null) {
            ButtonDefaults.outlinedButtonColors(contentColor = contentColor)
        } else {
            ButtonDefaults.outlinedButtonColors()
        },
        modifier = Modifier.fillMaxWidth().height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun SettingsCard(title: String, content: @Composable () -> Unit) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(16.dp)),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(16.dp),
        ) {
            Text(
                title,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            content()
        }
    }
}

/**
 * Settings: profile, household members + owner invite code, bank
 * connections (Plaid Link via the server link token, exchanged
 * server-side), sign out, and Delete Account behind two confirms.
 */
@Composable
fun SettingsScreen(
    client: SupabaseClient,
    householdId: String,
    onSignOut: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current

    var loading by remember(householdId) { mutableStateOf(true) }
    var busy by remember(householdId) { mutableStateOf(false) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }

    var displayName by remember(householdId) {
        mutableStateOf(client.currentUser?.displayName ?: "")
    }
    var email by remember(householdId) { mutableStateOf(client.currentUser?.email ?: "") }
    var household by remember(householdId) { mutableStateOf<Household?>(null) }
    var ownerId by remember(householdId) { mutableStateOf<String?>(null) }
    var members by remember(householdId) { mutableStateOf<List<MemberListRow>>(emptyList()) }
    var inviteCode by remember(householdId) { mutableStateOf<String?>(null) }
    var plaidItems by remember(householdId) { mutableStateOf<List<PlaidItemPublic>>(emptyList()) }
    var disconnectItem by remember(householdId) { mutableStateOf<PlaidItemPublic?>(null) }
    var deleteStep by remember(householdId) { mutableStateOf(0) } // 0 none, 1 first, 2 final

    suspend fun load() {
        loading = true
        try {
            runCatching { client.getUser() }.getOrNull()?.let { user ->
                if (displayName.isBlank()) displayName = user.displayName ?: ""
                email = user.email ?: email
            }
            household = client.postgrest.household(householdId)
            ownerId = client.postgrest.householdOwnerId(householdId)
            members = client.rpcs.listHouseholdMembers()
            inviteCode = client.postgrest.inviteCode(householdId)
            plaidItems = client.postgrest.plaidItems(householdId)
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    LaunchedEffect(householdId) { load() }

    // Plaid Link (SDK 5.x): FastOpenPlaidLink contract takes the
    // handler Plaid.create built from the server link token and
    // returns LinkSuccess / LinkExit. The public token is exchanged
    // server-side — it never touches a bank credential here.
    val plaidLauncher = rememberLauncherForActivityResult(
        contract = FastOpenPlaidLink(),
    ) { result ->
        when (result) {
            is LinkSuccess -> {
                busy = true
                scope.launch {
                    try {
                        val exchange = client.functions.plaidExchange(
                            householdId = householdId,
                            publicToken = result.publicToken,
                            institutionName = result.metadata.institution?.name,
                        )
                        message = when {
                            exchange.duplicate ->
                                "That bank is already connected."
                            exchange.connected -> "Bank connected."
                            else -> "Bank connection finished."
                        }
                        load()
                    } catch (e: Exception) {
                        error = StageException.displayMessageFor(e)
                    } finally {
                        busy = false
                    }
                }
            }
            is LinkExit -> {
                val detail = result.error?.displayMessage
                    ?: result.error?.errorMessage
                if (!detail.isNullOrBlank()) {
                    error = detail
                }
                busy = false
            }
            else -> busy = false
        }
    }

    fun connectBank() {
        if (busy) return
        busy = true
        error = null
        message = null
        scope.launch {
            try {
                val token = client.functions.plaidLink(householdId)
                val configuration = LinkTokenConfiguration.Builder()
                    .token(token.linkToken)
                    .build()
                val handler = Plaid.create(
                    context.applicationContext as Application,
                    configuration,
                )
                plaidLauncher.launch(handler)
                // busy clears in the launcher callback (success/exit).
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
                busy = false
            }
        }
    }

    fun run(successMessage: String, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = null
        message = null
        scope.launch {
            try {
                action()
                message = successMessage
                load()
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
            } finally {
                busy = false
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .padding(horizontal = 16.dp),
    ) {
        Spacer(Modifier.height(16.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "Settings",
                fontSize = 28.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
            if (loading) CircularProgressIndicator(color = StageBrandBlue)
        }
        message?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
        }
        error?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
        }
        Spacer(Modifier.height(12.dp))

        LazyColumn(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item {
                SettingsCard("Profile") {
                    OutlinedTextField(
                        value = displayName,
                        onValueChange = { displayName = it },
                        label = { Text("Name") },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (email.isNotBlank()) {
                        Text(
                            email,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    SettingsPrimaryButton("Save Name", enabled = !busy && displayName.isNotBlank()) {
                        val name = displayName.trim()
                        run("Name saved.") {
                            client.updateDisplayName(name)
                            client.rpcs.syncMyDisplayName(name)
                        }
                    }
                }
            }

            item {
                SettingsCard("Household") {
                    household?.let {
                        Text(
                            it.name,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                    }
                    members.forEach { member ->
                        Row {
                            Text(
                                member.resolvedDisplayName(
                                    ownMetadataName = client.currentUser?.displayName,
                                    isOwnRow = member.userId == client.currentUser?.id,
                                ),
                                color = MaterialTheme.colorScheme.onSurface,
                                modifier = Modifier.weight(1f),
                            )
                            Text(
                                when {
                                    member.userId == ownerId -> "Owner"
                                    member.role == HouseholdRoles.ADMIN -> "Admin"
                                    else -> "Member"
                                },
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                    val code = inviteCode
                    if (!code.isNullOrBlank()) {
                        Text(
                            "Invite Code From Household Owner",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            code,
                            fontSize = 22.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        SettingsSecondaryButton("Copy Invite Code", enabled = !busy) {
                            clipboard.setText(AnnotatedString(code))
                            message = "Invite code copied."
                        }
                    } else {
                        Text(
                            "Only the household owner can see the invite code.",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            item {
                SettingsCard("Bank Accounts") {
                    if (plaidItems.isEmpty()) {
                        Text(
                            "No bank connected yet.",
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    plaidItems.forEach { item ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(
                                    item.institutionName ?: "Bank",
                                    fontWeight = FontWeight.SemiBold,
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                                Text(
                                    buildString {
                                        append(
                                            item.status.replaceFirstChar { it.uppercase() },
                                        )
                                        item.lastSyncAt?.let {
                                            append(" · last synced ${it.take(10)}")
                                        }
                                    },
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            if (item.status == "active") {
                                TextButton(
                                    onClick = { disconnectItem = item },
                                    enabled = !busy,
                                ) {
                                    Text(
                                        "Disconnect",
                                        color = MaterialTheme.colorScheme.error,
                                    )
                                }
                            }
                        }
                    }
                    SettingsPrimaryButton(
                        if (busy) "Connecting…" else "Connect a Bank",
                        enabled = !busy,
                    ) { connectBank() }
                    if (plaidItems.any { it.status == "active" }) {
                        SettingsSecondaryButton("Sync Now", enabled = !busy) {
                            run("Sync finished.") {
                                when (val outcome = client.functions
                                    .plaidSyncAllowingPartialFailure(
                                        householdId,
                                        forceRefresh = true,
                                    )) {
                                    is PlaidSyncOutcome.Success -> Unit
                                    is PlaidSyncOutcome.Partial -> {
                                        val banks = outcome.failure.failedInstitutions
                                            .joinToString(", ")
                                        throw StageException.ValidationFailed(
                                            if (banks.isBlank()) {
                                                "Some banks could not sync. Try again."
                                            } else {
                                                "Could not sync: $banks. Try again."
                                            },
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            item {
                SettingsCard("Account") {
                    SettingsSecondaryButton("Sign Out", enabled = !busy) {
                        if (busy) return@SettingsSecondaryButton
                        busy = true
                        scope.launch {
                            try {
                                client.signOut()
                            } finally {
                                busy = false
                                onSignOut()
                            }
                        }
                    }
                    SettingsSecondaryButton(
                        "Delete Account",
                        enabled = !busy,
                        contentColor = MaterialTheme.colorScheme.error,
                    ) { deleteStep = 1 }
                }
            }

            item { Spacer(Modifier.height(20.dp)) }
        }
    }

    disconnectItem?.let { item ->
        AlertDialog(
            onDismissRequest = { disconnectItem = null },
            title = { Text("Disconnect ${item.institutionName ?: "this bank"}?") },
            text = {
                Text(
                    "New transactions from this bank will stop coming in. " +
                        "Transactions already in STAGE stay.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        disconnectItem = null
                        run("Bank disconnected.") {
                            client.functions.plaidDisconnect(householdId, item.plaidItemId)
                        }
                    },
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.error,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier.height(52.dp),
                ) { Text("Disconnect") }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = { disconnectItem = null },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.height(52.dp),
                ) { Text("Keep Connected") }
            },
        )
    }

    if (deleteStep == 1) {
        AlertDialog(
            onDismissRequest = { deleteStep = 0 },
            title = { Text("Delete your account?") },
            text = {
                Text(
                    "This deletes your STAGE account. If you are the last " +
                        "member of your household, the household and its data " +
                        "are deleted too. This cannot be undone.",
                )
            },
            confirmButton = {
                Button(
                    onClick = { deleteStep = 2 },
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.error,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier.height(52.dp),
                ) { Text("Continue") }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = { deleteStep = 0 },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.height(52.dp),
                ) { Text("Cancel") }
            },
        )
    }

    if (deleteStep == 2) {
        AlertDialog(
            onDismissRequest = { if (!busy) deleteStep = 0 },
            title = { Text("Are you sure?") },
            text = {
                Text(
                    "Your account will be deleted permanently, right now. " +
                        "There is no way to get it back.",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        if (busy) return@Button
                        busy = true
                        error = null
                        scope.launch {
                            try {
                                client.deleteAccount()
                                deleteStep = 0
                                onSignOut()
                            } catch (e: Exception) {
                                error = StageException.displayMessageFor(e)
                                deleteStep = 0
                            } finally {
                                busy = false
                            }
                        }
                    },
                    enabled = !busy,
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.error,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier.height(52.dp),
                ) { Text(if (busy) "Deleting…" else "Delete Permanently") }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = { deleteStep = 0 },
                    enabled = !busy,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.height(52.dp),
                ) { Text("Keep My Account") }
            },
        )
    }
}
