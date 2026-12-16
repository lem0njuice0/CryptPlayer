package com.cryptplayer.android

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.viewModels
import androidx.appcompat.app.AppCompatActivity
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import coil.ImageLoader
import coil.memory.MemoryCache
import com.cryptplayer.android.model.L10n
import com.cryptplayer.android.model.LocalAppLanguage
import com.cryptplayer.android.ui.CryptPlayerAppScreen
import com.cryptplayer.android.viewmodel.CryptPlayerViewModel

class MainActivity : AppCompatActivity() {

    private val vm: CryptPlayerViewModel by viewModels()
    private val isLockedState = mutableStateOf(false)
    private var suppressAutoAuthUntilBackground = false
    private var backgroundedAtMs: Long = 0L

    private lateinit var memoryOnlyImageLoader: ImageLoader

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Prevent screenshots and hide decrypted content in Android Recents switcher.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )

        // Strict memory-only Coil loader (disk cache completely disabled).
        memoryOnlyImageLoader = ImageLoader.Builder(this)
            .diskCache(null)
            .memoryCache {
                MemoryCache.Builder(this)
                    .maxSizePercent(0.15)
                    .build()
            }
            .build()

        isLockedState.value = vm.storage.appLockEnabled

        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                val ui by vm.ui.collectAsState()
                val locked by isLockedState

                CompositionLocalProvider(LocalAppLanguage provides ui.appLanguage) {
                    BackHandler(enabled = !locked && ui.activeVideo == null && ui.activePreview == null && ui.currentPath.isNotEmpty()) {
                        vm.navigateUp()
                    }

                    if (locked) {
                        LockScreen(onUnlock = { triggerBiometricUnlock() })
                    } else {
                        CryptPlayerAppScreen(
                            vm = vm,
                            memoryImageLoader = memoryOnlyImageLoader
                        )
                    }
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        vm.isAwaitingSystemPicker = false
        vm.refreshNetworkState()
        vm.onEnterForeground()
        if (vm.storage.appLockEnabled && !isLockedState.value && backgroundedAtMs > 0L) {
            val elapsedSec = (System.currentTimeMillis() - backgroundedAtMs) / 1000L
            if (elapsedSec >= vm.storage.lockGracePeriodSeconds) {
                isLockedState.value = true
            }
        }
        backgroundedAtMs = 0L
        if (isLockedState.value && !suppressAutoAuthUntilBackground) {
            triggerBiometricUnlock()
        }
    }

    override fun onStop() {
        super.onStop()
        if (vm.isAwaitingSystemPicker) {
            // Do not lock or stop server while system file picker is open.
            return
        }
        memoryOnlyImageLoader.memoryCache?.clear()
        vm.onEnterBackground()
        suppressAutoAuthUntilBackground = false
        backgroundedAtMs = System.currentTimeMillis()
        if (vm.storage.appLockEnabled && vm.storage.lockGracePeriodSeconds == 0) {
            isLockedState.value = true
        }
    }

    private fun triggerBiometricUnlock() {
        val authenticators = BiometricManager.Authenticators.BIOMETRIC_WEAK or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL
        val canAuth = BiometricManager.from(this).canAuthenticate(authenticators)
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            isLockedState.value = false
            return
        }

        val executor = ContextCompat.getMainExecutor(this)
        val prompt = BiometricPrompt(
            this,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    isLockedState.value = false
                    suppressAutoAuthUntilBackground = false
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                    suppressAutoAuthUntilBackground = true
                }
            }
        )
        val promptInfo = BiometricPrompt.PromptInfo.Builder()
            .setTitle(L10n.t("Unlock CryptPlayer", "CryptPlayer のロック解除"))
            .setSubtitle(L10n.t("Authenticate to access your encrypted drives", "暗号化ドライブへアクセスするには認証してください"))
            .setAllowedAuthenticators(authenticators)
            .build()
        prompt.authenticate(promptInfo)
    }
}

@Composable
private fun LockScreen(onUnlock: () -> Unit) {
    val lang = LocalAppLanguage.current
    Surface(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier.fillMaxSize().padding(32.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally
        ) {
            Icon(
                Icons.Default.Lock,
                contentDescription = null,
                modifier = Modifier.size(64.dp),
                tint = MaterialTheme.colorScheme.primary
            )
            Spacer(Modifier.height(16.dp))
            Text("CryptPlayer", style = MaterialTheme.typography.headlineMedium)
            Spacer(Modifier.height(8.dp))
            Text(
                lang.t("Locked to protect your encrypted files", "機密ファイルを保護するためロックされています"),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant
            )
            Spacer(Modifier.height(24.dp))
            Button(onClick = onUnlock) {
                Text(lang.t("Unlock", "ロックを解除"))
            }
        }
    }
}
