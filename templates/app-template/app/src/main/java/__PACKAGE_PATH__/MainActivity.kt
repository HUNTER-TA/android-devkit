package __PACKAGE_NAME__

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.androiddevkit.updater.UpdateConfig
import dev.androiddevkit.updater.ui.UpdateSectionCard
import dev.androiddevkit.updater.ui.rememberAppUpdateController

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            MaterialTheme {
                AppScreen()
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AppScreen() {
    val updateController = rememberAppUpdateController(
        config = UpdateConfig(
            owner = "__GITHUB_OWNER__",
            repo = "__APP_NAME__",
            currentVersionName = BuildConfig.VERSION_NAME,
            currentVersionCode = BuildConfig.VERSION_CODE,
            apkAssetPrefix = "__APP_NAME__",
            isPrivateRepo = __IS_PRIVATE__,
        ),
    )

    Scaffold(
        topBar = {
            TopAppBar(title = { Text("__DISPLAY_NAME__") })
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Text(
                text = "__DISPLAY_NAME__ v${BuildConfig.VERSION_NAME}",
                style = MaterialTheme.typography.headlineSmall,
            )
            UpdateSectionCard(controller = updateController)
        }
    }
}
