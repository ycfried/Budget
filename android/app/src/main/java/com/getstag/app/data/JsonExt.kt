package com.getstag.app.data

import org.json.JSONArray
import org.json.JSONObject

/**
 * Tolerant org.json accessors. Server rows are read defensively the
 * way the iOS Codable models decode: a missing/null optional is null,
 * a missing string/int/bool falls back to ""/0/false instead of
 * failing the whole screen (several iOS selects deliberately return
 * a column subset, e.g. refund-link candidates).
 */

internal fun JSONObject.optStringOrNull(key: String): String? =
    if (!has(key) || isNull(key)) null else optString(key).takeIf { it.isNotEmpty() || opt(key) is String }

internal fun JSONObject.str(key: String, default: String = ""): String =
    optStringOrNull(key) ?: default

internal fun JSONObject.intOrNull(key: String): Int? =
    if (!has(key) || isNull(key)) null else optInt(key)

internal fun JSONObject.int(key: String, default: Int = 0): Int = intOrNull(key) ?: default

internal fun JSONObject.longOrNull(key: String): Long? =
    if (!has(key) || isNull(key)) null else optLong(key)

internal fun JSONObject.boolOrNull(key: String): Boolean? =
    if (!has(key) || isNull(key)) null else optBoolean(key)

internal fun JSONObject.bool(key: String, default: Boolean = false): Boolean =
    boolOrNull(key) ?: default

/** A `{key: "value"}` JSON object column (fund_names, fund_icons, …). */
internal fun JSONObject.stringMap(key: String): Map<String, String> {
    val obj = optJSONObject(key) ?: return emptyMap()
    val out = LinkedHashMap<String, String>()
    for (k in obj.keys()) {
        if (!obj.isNull(k)) out[k] = obj.optString(k)
    }
    return out
}

/** A `{key: true/false}` JSON object column (fund_hidden). */
internal fun JSONObject.boolMap(key: String): Map<String, Boolean> {
    val obj = optJSONObject(key) ?: return emptyMap()
    val out = LinkedHashMap<String, Boolean>()
    for (k in obj.keys()) {
        if (!obj.isNull(k)) out[k] = obj.optBoolean(k)
    }
    return out
}

internal fun JSONObject.stringList(key: String): List<String>? {
    val arr = optJSONArray(key) ?: return null
    return List(arr.length()) { arr.optString(it) }
}

internal fun JSONArray.objects(): List<JSONObject> =
    List(length()) { optJSONObject(it) ?: JSONObject() }

/**
 * Build a JSON body from name/value pairs. A null value is sent as an
 * explicit JSON null (several RPCs distinguish "null" from "absent" —
 * e.g. clearing a nickname); callers that must OMIT a parameter
 * simply don't pass the pair. Nested Maps/Lists/JSONObjects pass
 * through.
 */
internal fun jsonBody(vararg pairs: Pair<String, Any?>): JSONObject {
    val obj = JSONObject()
    for ((key, value) in pairs) obj.put(key, jsonValue(value))
    return obj
}

internal fun jsonValue(value: Any?): Any = when (value) {
    null -> JSONObject.NULL
    is JSONObject, is JSONArray, is String, is Number, is Boolean -> value
    is Map<*, *> -> JSONObject().also { obj ->
        for ((k, v) in value) obj.put(k.toString(), jsonValue(v))
    }
    is Iterable<*> -> JSONArray().also { arr -> for (v in value) arr.put(jsonValue(v)) }
    else -> value.toString()
}
