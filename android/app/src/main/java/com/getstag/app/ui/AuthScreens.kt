package com.getstag.app.ui

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Visibility
import androidx.compose.material.icons.filled.VisibilityOff
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.SignInErrorMessage
import com.getstag.app.data.SignUpOutcome
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import kotlinx.coroutines.launch

private enum class AuthMode { SignIn, CreateAccount }
private enum class AuthStep { Credentials, Name, ForgotPassword }

/**
 * Sign In | Create Account, mirroring iOS AuthViews: segmented mode
 * switch, email + password (show/hide eye), confirm password when
 * creating, then a separate "Choose Your Name" step before the
 * account is created. Password ink is explicit white in dark mode
 * (see [StageFormField]). On success the session flow in
 * [StageApp] routes onward — this screen never navigates itself.
 */
@Composable
fun AuthScreens(client: SupabaseClient) {
    val context = LocalContext.current
    val prefs = remember {
        context.getSharedPreferences("stage_auth", Context.MODE_PRIVATE)
    }
    var mode by remember { mutableStateOf(AuthMode.SignIn) }
    var step by remember { mutableStateOf(AuthStep.Credentials) }
    var email by remember { mutableStateOf(prefs.getString("remembered_email", "") ?: "") }
    var password by remember { mutableStateOf("") }
    var confirmPassword by remember { mutableStateOf("") }
    var rememberMe by remember {
        mutableStateOf(prefs.getString("remembered_email", null) != null)
    }
    var message by remember { mutableStateOf<String?>(null) }
    var messageIsError by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun showError(text: String) {
        message = text
        messageIsError = true
    }

    fun saveRememberedEmail() {
        if (rememberMe) {
            prefs.edit().putString("remembered_email", email.trim()).apply()
        } else {
            prefs.edit().remove("remembered_email").apply()
        }
    }

    fun signIn() {
        val trimmedEmail = email.trim()
        when {
            trimmedEmail.isEmpty() -> return showError("Enter an email address to sign in.")
            password.isEmpty() -> return showError("Enter your password.")
        }
        busy = true
        message = null
        scope.launch {
            try {
                client.signIn(trimmedEmail, password)
                saveRememberedEmail()
                // Session flow routes onward; nothing else to do.
            } catch (e: StageException.InvalidCredentials) {
                // Name the wrong field when the server check can tell;
                // never guess when it cannot run.
                val exists = try {
                    client.checkEmailExists(trimmedEmail)
                } catch (_: Exception) {
                    null
                }
                showError(SignInErrorMessage.invalidCredentials(exists))
            } catch (e: Exception) {
                showError(stageErrorMessage(e))
            } finally {
                busy = false
            }
        }
    }

    fun createAccountTapped() {
        val trimmedEmail = email.trim()
        val error = when {
            trimmedEmail.isEmpty() -> "Enter an email address to create an account."
            !isValidEmail(trimmedEmail) -> "Enter a valid email address."
            password.isEmpty() -> "Enter a password of at least 8 characters."
            password.length < 8 -> "Password must be at least 8 characters."
            confirmPassword != password -> "Passwords do not match."
            else -> null
        }
        if (error != null) return showError(error)
        message = null
        step = AuthStep.Name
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
            // Brand block
            Text(
                text = "S.T.A.G.E.",
                fontSize = 40.sp,
                fontWeight = FontWeight.Medium,
                color = MaterialTheme.colorScheme.primary,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(8.dp))
            Text(
                text = "Guided spending, saving, and giving — shared in one place.",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                text = "Bank and email are read-only — nothing is ever moved or changed.",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(24.dp))

            when (step) {
                AuthStep.Credentials -> StageCard {
                    StageSegmentedTabs(
                        options = listOf("Sign In", "Create Account"),
                        selectedIndex = if (mode == AuthMode.SignIn) 0 else 1,
                        onSelect = { index ->
                            mode = if (index == 0) AuthMode.SignIn else AuthMode.CreateAccount
                            message = null
                            confirmPassword = ""
                        },
                    )
                    Spacer(Modifier.height(16.dp))
                    StageFormField(
                        label = "Email",
                        value = email,
                        onValueChange = {
                            email = it
                            message = null
                        },
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Email,
                            capitalization = KeyboardCapitalization.None,
                            autoCorrectEnabled = false,
                            imeAction = ImeAction.Next,
                        ),
                    )
                    Spacer(Modifier.height(14.dp))
                    PasswordField(
                        label = "Password",
                        value = password,
                        onValueChange = {
                            password = it
                            message = null
                        },
                    )
                    if (mode == AuthMode.CreateAccount) {
                        Spacer(Modifier.height(14.dp))
                        PasswordField(
                            label = "Confirm Password",
                            value = confirmPassword,
                            onValueChange = {
                                confirmPassword = it
                                message = null
                            },
                        )
                    }
                    message?.let { text ->
                        Spacer(Modifier.height(14.dp))
                        if (messageIsError) {
                            StageErrorBox(text) { message = null }
                        } else {
                            StageInfoBox(text) { message = null }
                        }
                    }
                    Spacer(Modifier.height(18.dp))
                    StagePrimaryButton(
                        text = when {
                            busy && mode == AuthMode.SignIn -> "Signing in…"
                            mode == AuthMode.SignIn -> "Sign In"
                            else -> "Create Account"
                        },
                        busy = busy,
                        onClick = {
                            if (mode == AuthMode.SignIn) signIn() else createAccountTapped()
                        },
                    )
                    if (mode == AuthMode.SignIn) {
                        Spacer(Modifier.height(8.dp))
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Checkbox(
                                checked = rememberMe,
                                onCheckedChange = { checked ->
                                    rememberMe = checked
                                    if (!checked) {
                                        prefs.edit().remove("remembered_email").apply()
                                    } else if (email.trim().isNotEmpty()) {
                                        prefs.edit()
                                            .putString("remembered_email", email.trim())
                                            .apply()
                                    }
                                },
                            )
                            Text(
                                text = "Remember me",
                                fontSize = 15.sp,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        }
                        TextButton(
                            onClick = {
                                message = null
                                step = AuthStep.ForgotPassword
                            },
                            modifier = Modifier.align(Alignment.CenterHorizontally),
                        ) {
                            Text(
                                text = "Forgot Password?",
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    }
                }

                AuthStep.Name -> NameStep(
                    client = client,
                    email = email.trim(),
                    password = password,
                    onBack = {
                        message = null
                        step = AuthStep.Credentials
                    },
                    onNeedsConfirmation = {
                        saveRememberedEmail()
                        mode = AuthMode.SignIn
                        password = ""
                        confirmPassword = ""
                        step = AuthStep.Credentials
                        message = "Check your email to confirm it, then sign in."
                        messageIsError = false
                    },
                    onSignedIn = { saveRememberedEmail() },
                )

                AuthStep.ForgotPassword -> ForgotPasswordStep(
                    client = client,
                    initialEmail = email.trim(),
                    onBack = {
                        message = null
                        step = AuthStep.Credentials
                    },
                )
            }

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
}

/** Password field with a show/hide eye; ink stays white in dark mode. */
@Composable
private fun PasswordField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
) {
    var visible by remember(label) { mutableStateOf(false) }
    StageFormField(
        label = label,
        value = value,
        onValueChange = onValueChange,
        keyboardOptions = KeyboardOptions(
            keyboardType = KeyboardType.Password,
            capitalization = KeyboardCapitalization.None,
            autoCorrectEnabled = false,
        ),
        visualTransformation = if (visible) {
            VisualTransformation.None
        } else {
            PasswordVisualTransformation()
        },
        trailingIcon = {
            IconButton(onClick = { visible = !visible }) {
                Icon(
                    imageVector = if (visible) {
                        Icons.Filled.VisibilityOff
                    } else {
                        Icons.Filled.Visibility
                    },
                    contentDescription = if (visible) "Hide $label" else "Show $label",
                    tint = MaterialTheme.colorScheme.primary,
                )
            }
        },
    )
}

/**
 * The name step of Create Account: first + last name are required
 * before the account exists, and the name is stored as the account's
 * display name at sign-up.
 */
@Composable
private fun NameStep(
    client: SupabaseClient,
    email: String,
    password: String,
    onBack: () -> Unit,
    onNeedsConfirmation: () -> Unit,
    onSignedIn: () -> Unit,
) {
    var firstName by remember { mutableStateOf("") }
    var lastName by remember { mutableStateOf("") }
    var message by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun createAccount() {
        val first = firstName.trim()
        val last = lastName.trim()
        val error = when {
            first.isEmpty() -> "Enter your first name."
            last.isEmpty() -> "Enter your last name."
            first.length > 40 || last.length > 40 ->
                "First and last names must be 40 characters or fewer."
            else -> null
        }
        if (error != null) {
            message = error
            return
        }
        busy = true
        message = null
        scope.launch {
            try {
                when (client.signUp(email, password, "$first $last")) {
                    is SignUpOutcome.SignedIn -> onSignedIn()
                    SignUpOutcome.NeedsConfirmation -> onNeedsConfirmation()
                }
            } catch (e: Exception) {
                message = if (
                    stageErrorMessage(e).lowercase().contains("already registered") ||
                    (e.message ?: "").lowercase().contains("already registered")
                ) {
                    "An account already exists for this email. Sign in instead."
                } else {
                    "Could not create the account. Try again."
                }
            } finally {
                busy = false
            }
        }
    }

    StageCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack, enabled = !busy) {
                Icon(
                    imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                    contentDescription = "Back",
                    tint = MaterialTheme.colorScheme.onSurface,
                )
            }
            Text(
                text = "Choose Your Name",
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.height(12.dp))
        StageFormField(
            label = "First Name",
            value = firstName,
            onValueChange = {
                firstName = it
                message = null
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Words,
                imeAction = ImeAction.Next,
            ),
        )
        Spacer(Modifier.height(14.dp))
        StageFormField(
            label = "Last Name",
            value = lastName,
            onValueChange = {
                lastName = it
                message = null
            },
            keyboardOptions = KeyboardOptions(
                capitalization = KeyboardCapitalization.Words,
                imeAction = ImeAction.Done,
            ),
        )
        message?.let { text ->
            Spacer(Modifier.height(14.dp))
            StageErrorBox(text) { message = null }
        }
        Spacer(Modifier.height(18.dp))
        StagePrimaryButton(
            text = if (busy) "Creating Account…" else "Create Account",
            busy = busy,
            onClick = { createAccount() },
        )
    }
}

@Composable
private fun ForgotPasswordStep(
    client: SupabaseClient,
    initialEmail: String,
    onBack: () -> Unit,
) {
    var email by remember { mutableStateOf(initialEmail) }
    var message by remember { mutableStateOf<String?>(null) }
    var messageIsError by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var sent by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()

    fun send() {
        val trimmed = email.trim()
        if (trimmed.isEmpty() || !isValidEmail(trimmed)) {
            message = "Enter a valid email address."
            messageIsError = true
            return
        }
        busy = true
        message = null
        scope.launch {
            try {
                client.requestPasswordReset(trimmed)
                sent = true
            } catch (e: Exception) {
                message = stageErrorMessage(e)
                messageIsError = true
            } finally {
                busy = false
            }
        }
    }

    StageCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = onBack, enabled = !busy) {
                Icon(
                    imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                    contentDescription = "Back",
                    tint = MaterialTheme.colorScheme.onSurface,
                )
            }
            Text(
                text = if (sent) "Check Your Email" else "Forgot Password?",
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
        Spacer(Modifier.height(12.dp))
        if (sent) {
            Text(
                text = "Check your inbox (and spam folder) for the link. " +
                    "The link opens the STAGE app, where you choose a new password. " +
                    "If the link has expired, send a fresh one from here.",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            message?.let { text ->
                Spacer(Modifier.height(14.dp))
                if (messageIsError) {
                    StageErrorBox(text) { message = null }
                } else {
                    StageInfoBox(text) { message = null }
                }
            }
            Spacer(Modifier.height(18.dp))
            StagePrimaryButton(text = "Done", onClick = onBack)
            Spacer(Modifier.height(12.dp))
            StageOutlineButton(
                text = if (busy) "Sending…" else "Send Again",
                enabled = !busy,
                onClick = { send() },
            )
        } else {
            Text(
                text = "Enter the email address for your account and we will " +
                    "send you a link to choose a new password.",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(14.dp))
            StageFormField(
                label = "Email",
                value = email,
                onValueChange = {
                    email = it
                    message = null
                },
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Email,
                    capitalization = KeyboardCapitalization.None,
                    autoCorrectEnabled = false,
                    imeAction = ImeAction.Done,
                ),
            )
            message?.let { text ->
                Spacer(Modifier.height(14.dp))
                if (messageIsError) {
                    StageErrorBox(text) { message = null }
                } else {
                    StageInfoBox(text) { message = null }
                }
            }
            Spacer(Modifier.height(18.dp))
            StagePrimaryButton(
                text = if (busy) "Sending…" else "Send Reset Link",
                busy = busy,
                onClick = { send() },
            )
        }
    }
}

private fun isValidEmail(email: String): Boolean {
    val trimmed = email.trim()
    if (trimmed.isEmpty() || trimmed.any { it.isWhitespace() }) return false
    val parts = trimmed.split("@")
    return parts.size == 2 &&
        parts[0].isNotEmpty() &&
        parts[1].isNotEmpty() &&
        parts[1].contains(".")
}
