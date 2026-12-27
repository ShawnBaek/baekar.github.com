plugins { id("com.android.application") }

android {
    namespace = "com.baekar.demo"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.baekar.demo"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
        }
    }
}

dependencies { implementation(project(":sdk")) }
