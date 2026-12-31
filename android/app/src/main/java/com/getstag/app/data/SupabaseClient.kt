package com.getstag.app.data

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

/**
 * Supabase Auth via the GoTrue REST API, mirroring iOS
 * `SupabaseClient.swift` (no supabase-kt dependency):
 *
 *   sign-up:  POST /auth/v1/signup            {email, password, data:{full_name}}
 *   sign-in:  POST /auth/v1/token?grant_type=password
 *   refresh:  POST /auth/v1/token?grant_type=refresh_token
 *   sign-out: POST /auth/v1/logout
 *   reset:    POST /auth/v1/recover           {email, redirect_to?}
 *   get user: GET  /auth/v1/user
 *   update:   PUT  /auth/v1/user              {password | email | data:{full_name}}
 *
 * Auth requests go to [SupabaseConfig.authUrl] (auth.getstag.us
 * proxy); REST/functions stay on [SupabaseConfig.baseUrl].
 *
 * All other clients ([postgrest], [rpcs], [functions]) authenticate
 * through [validAccessToken], so a 401 anywhere funnels through the
 * same refresh + expiry path. Concurrent refreshes coalesce onto one
 * network call (mutex + double-checked expiry).
 *
 * Construct once (e.g. in the Application / a DI holder):
 * `SupabaseClient(context)` — session persists encrypted via
 * [KeystoreSessionStore].
 */
class SupabaseClient(
    val config: SupabaseConfig = SupabaseConfig.LIVE,
    private val store: SessionStore,
    private val transport: HttpTransport =
        HttpURLConnectionTransport(config.requestTimeoutMillis),
) {
    /** Convenience: encrypted on-device session persistence. */
    constructor(
        context: Context,
        config: SupabaseConfig = SupabaseConfig.LIVE,
    ) : this(config, KeystoreSessionStore(context))

    private val _sessionState = MutableStateFlow(store.load())

    /** Live session for UI routing; null = signed out. May be expired. */
    val sessionState: StateFlow<AuthSession?> = _sessionState.asStateFlow()

    val currentSession: AuthSession? get() = _sessionState.value
    val isSignedIn: Boolean get() = currentSession != null
    val currentUser: AuthUser? get() = currentSession?.user

    private val refreshMutex = Mutex()

    val postgrest: PostgrestClient by lazy {
        PostgrestClient(config, tokenProvider = { validAccessToken() }, transport)
    }
    val rpcs: RpcClient by lazy {
        RpcClient(config, tokenProvider = { validAccessToken() }, transport)
    }
    val functions: EdgeFunctionsClient by lazy {
        EdgeFunctionsClient(config, tokenProvider = { validAccessToken() }, transport)
    }

    private fun setSession(session: AuthSession?) {
        _sessionState.value = session
        store.save(session)
    }

    /** Install a session obtained outside the password flow (deep link). */
    fun restoreSession(session: AuthSession) = setSession(session)

    /**
     * A valid access token, refreshing first when the stored token is
     * stale. Throws [StageException.SessionExpired] when there is no
     * session or the refresh is refused — send the user to sign in.
     */
    suspend fun validAccessToken(): String {
        val session = currentSession ?: throw StageException.SessionExpired()
        if (!session.needsRefresh(config.refreshLeewayMillis)) return session.accessToken
        return refreshAccessToken()
    }

    /**
     * Refresh the access token. Concurrent callers coalesce: the
     * first refreshes, the rest reuse its result instead of racing
     * the refresh-token endpoint with a rotating token.
     */
    suspend fun refreshAccessToken(): String = refreshMutex.withLock {
        val session = currentSession ?: throw StageException.SessionExpired()
        // Another caller may have refreshed while we waited.
        if (!session.needsRefresh(config.refreshLeewayMillis)) return@withLock session.accessToken
        val refreshed = performRefresh(session.refreshToken)
        setSession(refreshed)
        refreshed.accessToken
    }

    private suspend fun performRefresh(refreshToken: String): AuthSession {
        val response = authRequest(
            path = "token",
            query = listOf("grant_type" to "refresh_token"),
            method = "POST",
            accessToken = null,
            body = jsonBody("refresh_token" to refreshToken),
        )
        if (!response.isSuccess) {
            // A refused refresh means the session is dead: clear it so
            // the app does not keep retrying a dead token.
            if (response.status == 400 || response.status == 401) {
                setSession(null)
                throw StageException.SessionExpired()
            }
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        return parseSession(response.body, "Could not read the refreshed session.")
    }

    // MARK: Auth flows

    /**
     * Sign in with email + password. Wrong credentials throw
     * [StageException.InvalidCredentials] (refine per-field with
     * [checkEmailExists] + [SignInErrorMessage]).
     */
    suspend fun signIn(email: String, password: String): AuthSession {
        val response = authRequest(
            path = "token",
            query = listOf("grant_type" to "password"),
            method = "POST",
            accessToken = null,
            body = jsonBody("email" to email, "password" to password),
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        val session = parseSession(response.body, "Could not read the session.")
        setSession(session)
        return session
    }

    /**
     * Create an account. The name is required and stored as auth
     * metadata `full_name` at sign-up. With email confirmation on,
     * returns [SignUpOutcome.NeedsConfirmation]; [redirectTo] is the
     * confirmation link's destination (an allow-listed app deep link).
     */
    suspend fun signUp(
        email: String,
        password: String,
        fullName: String,
        redirectTo: String? = null,
    ): SignUpOutcome {
        val body = jsonBody(
            "email" to email,
            "password" to password,
            "data" to mapOf("full_name" to fullName),
        )
        if (redirectTo != null) body.put("redirect_to", redirectTo)
        val response = authRequest(
            path = "signup",
            method = "POST",
            accessToken = null,
            body = body,
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        val session = response.body.toJsonObjectOrNull()?.let(AuthSession::fromJsonOrNull)
        return if (session != null) {
            setSession(session)
            SignUpOutcome.SignedIn(session)
        } else {
            SignUpOutcome.NeedsConfirmation
        }
    }

    /**
     * Sign out. The local session is cleared even if the network
     * call fails — a sign-out must never leave credentials behind.
     */
    suspend fun signOut() {
        val token = currentSession?.accessToken
        if (token != null) {
            try {
                authRequest(
                    path = "logout",
                    method = "POST",
                    accessToken = token,
                    body = JSONObject(),
                )
            } catch (_: StageException) {
                // Best effort; local clear below is unconditional.
            }
        }
        setSession(null)
    }

    /**
     * Request a password-reset email. Wording stays generic either
     * way — it must not reveal whether an account exists.
     */
    suspend fun requestPasswordReset(email: String, redirectTo: String? = null) {
        val body = jsonBody("email" to email)
        if (redirectTo != null) body.put("redirect_to", redirectTo)
        val response = authRequest(
            path = "recover",
            method = "POST",
            accessToken = null,
            body = body,
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
    }

    /** Exchange a PKCE recovery code from a reset deep link for a session. */
    suspend fun exchangeRecoveryCode(code: String): AuthSession {
        val response = authRequest(
            path = "token",
            query = listOf("grant_type" to "pkce"),
            method = "POST",
            accessToken = null,
            body = jsonBody("auth_code" to code),
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        val session = parseSession(response.body, "Could not read the session.")
        setSession(session)
        return session
    }

    /**
     * Adopt a session from tokens carried by an auth deep link
     * (reset / email-confirmed). Tokens are validated by fetching
     * the user; a bad token throws and no session is stored.
     */
    suspend fun adoptSessionFromTokens(
        accessToken: String,
        refreshToken: String,
        expiresInSeconds: Long,
    ) {
        val response = authRequest(
            path = "user",
            method = "GET",
            accessToken = accessToken,
            body = null,
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        val user = response.body.toJsonObjectOrNull()?.let(AuthUser::fromJson)
            ?: throw StageException.DecodingError("Could not read the signed-in user.")
        setSession(
            AuthSession(
                accessToken = accessToken,
                refreshToken = refreshToken,
                tokenType = "bearer",
                expiresAtMillis = System.currentTimeMillis() + expiresInSeconds * 1000,
                user = user,
            ),
        )
    }

    /** Change the password (minimum 8 chars, enforced by the caller). */
    suspend fun changePassword(newPassword: String) {
        updateUser(jsonBody("password" to newPassword))
    }

    suspend fun updateDisplayName(name: String): AuthUser =
        updateUser(jsonBody("data" to mapOf("full_name" to name)))

    /** A confirmation goes to the NEW address before it takes effect. */
    suspend fun updateEmail(email: String): AuthUser =
        updateUser(jsonBody("email" to email))

    suspend fun getUser(): AuthUser {
        val token = validAccessToken()
        val response = authRequest(
            path = "user",
            method = "GET",
            accessToken = token,
            body = null,
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        return response.body.toJsonObjectOrNull()?.let(AuthUser::fromJson)
            ?: throw StageException.DecodingError("Could not read the signed-in user.")
    }

    /**
     * Delete the account via the `delete-account` Edge Function,
     * then sign out locally. Works with no household too. The UI
     * must confirm twice before calling this.
     */
    suspend fun deleteAccount() {
        functions.deleteAccount()
        setSession(null)
    }

    /** See [EdgeFunctionsClient.checkEmailExists]. */
    suspend fun checkEmailExists(email: String): Boolean = functions.checkEmailExists(email)

    // MARK: Internals

    private suspend fun updateUser(fields: JSONObject): AuthUser {
        val token = validAccessToken()
        val response = authRequest(
            path = "user",
            method = "PUT",
            accessToken = token,
            body = fields,
        )
        if (!response.isSuccess) {
            throw StageException.fromAuthResponse(response.status, response.body)
        }
        val user = response.body.toJsonObjectOrNull()?.let(AuthUser::fromJson)
            ?: throw StageException.DecodingError("Could not read the updated user.")
        currentSession?.let { setSession(it.copy(user = user)) }
        return user
    }

    private fun parseSession(body: String, errorDetail: String): AuthSession =
        body.toJsonObjectOrNull()?.let(AuthSession::fromJsonOrNull)
            ?: throw StageException.DecodingError(errorDetail)

    private suspend fun authRequest(
        path: String,
        query: List<Pair<String, String>> = emptyList(),
        method: String,
        accessToken: String?,
        body: JSONObject?,
    ): HttpResponse {
        val headers = mutableMapOf(
            "Content-Type" to "application/json",
            "apikey" to config.anonKey,
        )
        if (accessToken != null) headers["Authorization"] = "Bearer $accessToken"
        return transport.send(
            HttpRequest(
                method = method,
                url = buildUrl("${config.authBaseUrl}/$path", query),
                headers = headers,
                body = body?.toString(),
            ),
        )
    }
}
