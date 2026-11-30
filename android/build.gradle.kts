allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

// Ensure Gradle uses a valid JDK if the supplied javaHome points to Android Studio JBR
run {
    fun isValidJdk(path: String?): Boolean {
        if (path == null) return false
        val f = java.io.File(path)
        if (!f.exists()) return false
        // check for java executable
        val exe = if (System.getProperty("os.name").toLowerCase().contains("win")) "bin\\java.exe" else "bin/java"
        return java.io.File(f, exe).exists()
    }

    val supplied = System.getProperty("java.home")
    if (!isValidJdk(supplied) || (supplied != null && supplied.endsWith("jbr", ignoreCase = true))) {
        val envJavaHome = System.getenv("JAVA_HOME")
        val candidates = listOfNotNull(envJavaHome, "C:/Program Files/Java/jdk-17", "C:/Program Files/Java/jdk1.8.0_202")
        val selected = candidates.firstOrNull { isValidJdk(it) }
        if (selected != null) {
            System.setProperty("org.gradle.java.home", selected)
            println("[build.gradle.kts] org.gradle.java.home set to $selected")
        } else {
            println("[build.gradle.kts] Warning: no valid JDK found to override java.home ($supplied)")
        }
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}

// MIRI-JVM-17
// AGP 8 finalizes both android.compileOptions and the JavaCompile task
// properties before any root-script hook can reach them - hence
// "sourceCompatibility has been finalized". The Java side of a plugin
// subproject cannot be raised from here.
//
// Kotlin's jvmTarget is NOT finalized, so align downward instead: tflite_flutter
// declares Java 1.8, so its Kotlin compiles to 1.8 too and the two agree.
// Scoped to that one plugin on purpose - applying it everywhere would break any
// plugin that legitimately builds at 17.
//
// Nothing about :app changes. MIRI's own Kotlin and the TFLite model still build
// and run at 17; only the plugin's internal sources drop to 1.8, which is what
// its author targeted anyway.
subprojects {
    if (name == "tflite_flutter") {
        tasks.matching { it.name.startsWith("compile") && it.name.endsWith("Kotlin") }
            .configureEach {
                println("[MIRI-JVM-17] jvmTarget 1.8 -> :" + project.name + ":" + name)
                withGroovyBuilder {
                    "kotlinOptions" {
                        "setJvmTarget"("1.8")
                    }
                }
            }
    }
}
