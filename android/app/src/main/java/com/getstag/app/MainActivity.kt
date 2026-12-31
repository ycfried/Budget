package com.getstag.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.ui.Modifier
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import com.getstag.app.ui.StageApp
import com.getstag.app.ui.theme.StageTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        installSplashScreen()
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            StageTheme {
                Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = MaterialTheme.colorScheme.background
                ) {
                    // Debug builds only: `am start --ei tour_step N`
                    // renders the seeded demo walkthrough at step N
                    // for emulator screenshots. Release ignores it.
                    val tourStep = if (BuildConfig.DEBUG) {
                        intent.getIntExtra("tour_step", -1)
                    } else {
                        -1
                    }
                    StageApp(demoTourStep = tourStep.takeIf { it >= 0 })
                }
            }
        }
    }
}
