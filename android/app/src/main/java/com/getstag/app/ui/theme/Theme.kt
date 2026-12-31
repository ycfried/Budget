package com.getstag.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

// STAGE brand: blue/white, matching iOS. Solid fills use the fixed brand
// blue #2F6BFF with white text in both modes; the pale #7AA5FF is only
// the dark-mode primary *text/icon* colour, never a solid fill.
val StageBrandBlue = Color(0xFF2F6BFF)
val StageDarkPrimary = Color(0xFF7AA5FF)
val StageInk = Color(0xFF0F172A)

private val LightColors = lightColorScheme(
    primary = StageBrandBlue,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFEEF4FF),
    onPrimaryContainer = StageInk,
    secondary = StageBrandBlue,
    onSecondary = Color.White,
    secondaryContainer = Color(0xFFEEF4FF),
    onSecondaryContainer = StageInk,
    tertiary = Color(0xFF0288DD),
    onTertiary = Color.White,
    background = Color.White,
    onBackground = StageInk,
    surface = Color.White,
    onSurface = StageInk,
    surfaceVariant = Color(0xFFEEF4FF),
    onSurfaceVariant = Color(0xFF475569),
    outline = Color(0xFFE5E7EB),
    outlineVariant = Color(0xFFECECF1),
    error = Color(0xFFDC2626),
    onError = Color.White,
    errorContainer = Color(0xFFFEF2F2),
    onErrorContainer = Color(0xFF991B1B)
)

private val DarkColors = darkColorScheme(
    primary = StageDarkPrimary,
    onPrimary = Color(0xFF0B1220),
    primaryContainer = Color(0xFF16305E),
    onPrimaryContainer = Color(0xFFDCE9FF),
    secondary = StageDarkPrimary,
    onSecondary = Color(0xFF0B1220),
    secondaryContainer = Color(0xFF16305E),
    onSecondaryContainer = Color(0xFFDCE9FF),
    tertiary = Color(0xFF38BDF8),
    onTertiary = Color(0xFF0B1220),
    background = Color(0xFF0B1220),
    onBackground = Color(0xFFF1F5F9),
    surface = Color(0xFF111A2E),
    onSurface = Color(0xFFF1F5F9),
    surfaceVariant = Color(0xFF1B2947),
    onSurfaceVariant = Color(0xFFB6C2D9),
    outline = Color(0xFF334155),
    outlineVariant = Color(0xFF1E293B),
    error = Color(0xFFF87171),
    onError = Color(0xFF0B1220),
    errorContainer = Color(0xFF450A0A),
    onErrorContainer = Color(0xFFFECACA)
)

/**
 * App theme. Follows the system dark-mode setting by default; feature
 * code can pass [darkTheme] explicitly for an in-app appearance setting.
 * Dynamic colour is deliberately off so the brand blue/white identity
 * matches iOS on every device.
 */
@Composable
fun StageTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = if (darkTheme) DarkColors else LightColors,
        typography = Typography(),
        content = content
    )
}
