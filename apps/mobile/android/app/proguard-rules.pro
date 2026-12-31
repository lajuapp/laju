# LAJU Custom Native Bridges, Foreground Push Service, BroadcastReceiver & Ringtone
-keep class com.laju.mobile.** { *; }

# WebRTC JNI callbacks from libjingle_peerconnection_so.so
-keep class org.webrtc.** { *; }
-keep class com.cloudwebrtc.webrtc.** { *; }
-dontwarn org.webrtc.**

# Preserve native JNI methods across all plugins
-keepclasseswithmembernames class * {
    native <methods>;
}

# Note: Flutter, mobile_scanner, Google Play Services MLKit, CameraX,
# flutter_secure_storage (Tink), sqflite, and androidx.biometric already ship
# their own minimal consumer ProGuard rules inside their AARs.
