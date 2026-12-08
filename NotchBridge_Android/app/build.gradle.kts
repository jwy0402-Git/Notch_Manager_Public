plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// 화면 표기용 릴리스 빌드 번호(v0.1.3 B5) — versionCode와 다르다. 앱 타깃 CURRENT_PROJECT_VERSION(릴리스 식별자 v<버전>_B<빌드>)을 그대로 쓴다.
// 게시 스크립트(build-android.sh)가 APK 매니페스트의 표기(meta-data)를 NOTCH_EXPECTED_BUILD와 비교한다. 읽지 못하면 0 = 개발 빌드.
val nbReleaseBuild: Int = run {
    val pbx = rootProject.file("../Notch_Management/Notch_Management.xcodeproj/project.pbxproj")
    if (!pbx.exists()) 0 else pbx.readLines().firstNotNullOfOrNull { line ->
        line.trim().removePrefix("CURRENT_PROJECT_VERSION = ").takeIf { it != line.trim() }?.trimEnd(';')?.trim()?.toIntOrNull()
    } ?: 0
}

// 릴리스 서명은 네 환경 변수가 모두 있을 때만 구성한다. 비밀은 파일에서 읽지 않고 출력하지도 않는다.
val releaseSigningEnv: Map<String, String>? = run {
    val keys = listOf(
        "NOTCHBRIDGE_KEYSTORE_FILE",
        "NOTCHBRIDGE_KEYSTORE_PASSWORD",
        "NOTCHBRIDGE_KEY_ALIAS",
        "NOTCHBRIDGE_KEY_PASSWORD",
    )
    val values = keys.associateWith { System.getenv(it).orEmpty() }
    if (values.values.all { it.isNotEmpty() }) values else null
}

android {
    namespace = "com.nixuslab.notchbridge"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.nixuslab.notchbridge"
        minSdk = 29
        targetSdk = 36
        // v0.1.3 B6(2026-11-17): 게시본(B5) versionCode 6보다 크게. 게시 파일 이름은 릴리스 식별자(NotchBridge_Android_v0.1.3_B6.apk).
        // versionCode는 릴리스 빌드 번호와 다르다 — 화면 표기용 빌드 번호는 NB_RELEASE_BUILD(아래, pbxproj에서 읽음).
        // v0.1.3 B8(2026-11-21): 마지막 게시 APK(versionCode 7)보다 크게.
        // v0.1.3 B13(2026-11-26): B12 APK(versionCode 12) 위에 설치되도록 — 텍스트 대기 24시간·재시작 유지·대기 중 앱 유지.
        // v0.1.4 B1(2026-12-07): B13 APK(versionCode 13) 위에 설치되도록 — Galaxy Tab 확장 화면·작업 공간.
        // v0.1.4 B2(2026-12-08): B1 후보 APK(versionCode 14) 위에 설치되도록 — 같은 네트워크의 Mac 화면 · 확장/복제 선택.
        versionCode = 15
        versionName = "0.1.4"
        buildConfigField("int", "NB_RELEASE_BUILD", nbReleaseBuild.toString())
        manifestPlaceholders["nbReleaseId"] = "v${versionName}_B$nbReleaseBuild"
    }

    signingConfigs {
        if (releaseSigningEnv != null) {
            create("release") {
                storeFile = file(releaseSigningEnv.getValue("NOTCHBRIDGE_KEYSTORE_FILE"))
                storePassword = releaseSigningEnv.getValue("NOTCHBRIDGE_KEYSTORE_PASSWORD")
                keyAlias = releaseSigningEnv.getValue("NOTCHBRIDGE_KEY_ALIAS")
                keyPassword = releaseSigningEnv.getValue("NOTCHBRIDGE_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // R8 최소화는 B1에서 끔(런타임 검증 전에는 켜지 않는다).
            isMinifyEnabled = false
            signingConfig = if (releaseSigningEnv != null) signingConfigs.getByName("release") else null
        }
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources {
            excludes += setOf("META-INF/versions/9/OSGI-INF/MANIFEST.MF", "META-INF/DEPENDENCIES")
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = false
    }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2025.10.00")
    implementation(composeBom)
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    // X.509 자체 서명 인증서 생성 전용(JCA provider로 등록하지 않는다).
    implementation("org.bouncycastle:bcpkix-jdk18on:1.82")

    testImplementation("junit:junit:4.13.2")
}

// 릴리스 노트(v0.1.3 B6): 저장소의 RELEASES.md를 APK 자산으로 넣는다(버전 표기를 누르면 이 빌드 항목을 보인다).
abstract class CopyReleaseNotes : DefaultTask() {
    @get:InputFile abstract val source: RegularFileProperty
    @get:OutputDirectory abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        source.get().asFile.copyTo(outputDir.get().file("RELEASES.md").asFile, overwrite = true)
    }
}

androidComponents {
    onVariants { variant ->
        val name = variant.name.replaceFirstChar { it.uppercase() }
        val task = tasks.register<CopyReleaseNotes>("copyReleaseNotes$name") {
            source.set(rootProject.layout.projectDirectory.file("../Notch_Management/RELEASES.md"))
        }
        variant.sources.assets?.addGeneratedSourceDirectory(task, CopyReleaseNotes::outputDir)
    }
}
