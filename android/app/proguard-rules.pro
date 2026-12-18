# Shizuku starts FileService in its own process by class name and calls its
# constructor by reflection, so keep it and its AIDL interface intact.
-keep class io.github.branded4lifee.kotormodmanager.FileService { *; }
-keep class io.github.branded4lifee.kotormodmanager.IFileService { *; }
-keep class io.github.branded4lifee.kotormodmanager.IFileService$* { *; }
-keep class rikka.shizuku.** { *; }

# Flutter references Play Core for deferred components, which this app doesn't use.
-dontwarn com.google.android.play.core.**
