plugins { id("com.android.library") }

android {
    namespace = "com.baekar.engine"
    compileSdk = 36
    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
    }
}
