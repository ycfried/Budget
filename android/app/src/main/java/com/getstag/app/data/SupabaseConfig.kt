package com.getstag.app.data

/**
 * Connection constants, mirroring iOS `SupabaseConfiguration` /
 * `Configuration.swift` and the web app's `config.js`.
 *
 * The anon key is the publishable client key — public by design,
 * already shipped in the web app. Row Level Security + Edge Functions
 * enforce who sees what; the key alone grants nothing. The
 * service-role key must NEVER appear here or anywhere in the app.
 *
 * Auth-only routing (iOS build 54): GoTrue requests go to the
 * Cloudflare Worker proxy `auth.getstag.us` so sign-in surfaces show
 * getstag.us instead of the Supabase project URL. REST (PostgREST +
 * RPC) and Edge Functions stay on [baseUrl] — an auth-proxy outage
 * then only affects sign-in/refresh, never data reads.
 */
data class SupabaseConfig(
    val baseUrl: String = "https://tnkhvdkmwmwiogiienee.supabase.co",
    val authUrl: String = "https://auth.getstag.us",
    val anonKey: String = "sb_publishable_P2phsf7AYX38dbmxOEZKzQ_uw168MZP",
    /** Per-request timeout; a hung request fails as [StageException.TimedOut]. */
    val requestTimeoutMillis: Int = 30_000,
    /** Refresh the access token this far before it expires. */
    val refreshLeewayMillis: Long = 60_000,
) {
    val authBaseUrl: String get() = "$authUrl/auth/v1"
    val restBaseUrl: String get() = "$baseUrl/rest/v1"
    val functionsBaseUrl: String get() = "$baseUrl/functions/v1"

    companion object {
        val LIVE = SupabaseConfig()
    }
}
