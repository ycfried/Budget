package com.getstag.app.data

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.net.UnknownHostException

/** One HTTP request. [body] is already-serialized JSON, or null. */
data class HttpRequest(
    val method: String,
    val url: String,
    val headers: Map<String, String> = emptyMap(),
    val body: String? = null,
)

data class HttpResponse(
    val status: Int,
    val body: String,
    /** Response headers, keys lower-cased, first value each. */
    val headers: Map<String, String> = emptyMap(),
) {
    val isSuccess: Boolean get() = status in 200..299
}

/**
 * Transport seam (iOS `HTTPTransport`): production is
 * [HttpURLConnectionTransport]; tests can substitute a fake.
 * Implementations throw [StageException] for transport failures only —
 * HTTP error statuses come back as [HttpResponse] for the caller to
 * classify, exactly like iOS.
 */
fun interface HttpTransport {
    suspend fun send(request: HttpRequest): HttpResponse
}

/**
 * HttpURLConnection transport — no third-party HTTP dependency in the
 * data layer. Runs on [Dispatchers.IO]; every request carries the
 * configured timeout so a hung request surfaces as
 * [StageException.TimedOut] instead of spinning forever.
 */
class HttpURLConnectionTransport(
    private val timeoutMillis: Int = SupabaseConfig.LIVE.requestTimeoutMillis,
) : HttpTransport {

    override suspend fun send(request: HttpRequest): HttpResponse =
        withContext(Dispatchers.IO) {
            var connection: HttpURLConnection? = null
            try {
                connection = (URL(request.url).openConnection() as HttpURLConnection).apply {
                    requestMethod = request.method
                    connectTimeout = timeoutMillis
                    readTimeout = timeoutMillis
                    useCaches = false
                    for ((name, value) in request.headers) setRequestProperty(name, value)
                    if (request.body != null) {
                        doOutput = true
                        outputStream.use { it.write(request.body.toByteArray(Charsets.UTF_8)) }
                    }
                }
                val status = connection.responseCode
                val stream = if (status in 200..299) connection.inputStream else connection.errorStream
                val body = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
                val headers = HashMap<String, String>()
                for ((name, values) in connection.headerFields) {
                    if (name != null && values.isNotEmpty()) {
                        headers[name.lowercase()] = values.first()
                    }
                }
                HttpResponse(status, body, headers)
            } catch (e: CancellationException) {
                throw e
            } catch (_: SocketTimeoutException) {
                throw StageException.TimedOut()
            } catch (_: UnknownHostException) {
                throw StageException.NetworkOffline()
            } catch (e: IOException) {
                val detail = e.message ?: ""
                if ("Unable to resolve host" in detail || "No address associated" in detail) {
                    throw StageException.NetworkOffline()
                }
                throw StageException.NetworkError(
                    detail.ifEmpty { "The connection failed. Check your connection and try again." },
                )
            } finally {
                connection?.disconnect()
            }
        }
}

/**
 * Percent-encode one query name/value. PostgREST structural
 * characters (`,` `.` `(` `)` `*`) stay literal — `in.(a,b)`,
 * `or=(x.eq.1,y.eq.2)`, `ilike.*stem*` need them — while `%`, `&`,
 * `=`, `+`, `#`, spaces, quotes etc. are encoded.
 */
internal fun encodeQueryComponent(raw: String): String {
    val out = StringBuilder(raw.length)
    for (byte in raw.toByteArray(Charsets.UTF_8)) {
        val c = byte.toInt().toChar()
        val keep = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' ||
            c == '-' || c == '_' || c == '~' || c == '.' ||
            c == ',' || c == '(' || c == ')' || c == '*'
        if (keep && byte.toInt() in 0..127) {
            out.append(c)
        } else {
            out.append('%').append("%02X".format(byte.toInt() and 0xFF))
        }
    }
    return out.toString()
}

internal fun buildUrl(base: String, query: List<Pair<String, String>>): String {
    if (query.isEmpty()) return base
    return query.joinToString(separator = "&", prefix = "$base?") { (name, value) ->
        "${encodeQueryComponent(name)}=${encodeQueryComponent(value)}"
    }
}
