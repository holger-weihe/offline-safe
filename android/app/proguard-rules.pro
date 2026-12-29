# Bouncy Castle registers its algorithms and keystores by class name, so R8
# cannot see that they are used. Without these rules a release build drops
# them and importing a PFX/PKCS#12 file fails with a KeyStoreException.
-keep class org.bouncycastle.** { *; }
-dontwarn org.bouncycastle.**
