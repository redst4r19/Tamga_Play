# Tamga Play V2.0 — Google Play Beta Hazırlık Kontrol Listesi

Bu belge, **Tamga Play** uygulamasının Google Play Internal / Closed Testing yayınına geçişi için mevcut teknik durumu ve kalan mağaza adımlarını özetler.

## 1. Şu An Otomatik Doğrulananlar (GitHub Actions)
- `flutter analyze --no-fatal-infos` ve otomatik Flutter testleri
- Media3 Kotlin birim testleri
- Release APK (`Tamga-Play-V2.0.apk`) ve Google Play App Bundle (`Tamga-Play-Beta.aab`)
- Telefon (`LAUNCHER`) + Android TV (`LEANBACK_LAUNCHER`) başlatıcıları
- Uygulama adı (`Tamga Play`), uygulama ikonu ve TV banner doğrulaması
- `arm64-v8a` 64-bit yerel kütüphane ve 16 KiB ELF sayfa hizalama (`zipalign -P 16` + `readelf`)
- `diagnostics/signing-mode.txt` çıktısı (debug fallback vs. kalıcı release keystore durumu)

## 2. Google Play Yüklemesi Öncesi Kalan Zorunlu Adımlar
1. **Kalıcı `applicationId` seçimi:**
   - Mevcut geliştirme kimliği `com.example.iptv_player` olarak korunmaktadır.
   - Google Play `com.example.*` paket adlarını reddeder; yayına geçmeden önce kalıcı bir paket adı (örn. `com.tamgaplay.app`) belirlenip sabitlenmelidir.
2. **Kalıcı Upload Keystore ve Play App Signing:**
   - Yerelde kalıcı bir upload keystore oluşturun:
     ```bash
     keytool -genkey -v -keystore tamga-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias tamga-upload
     ```
   - Base64 çıktısını alıp GitHub Repository Secrets altına şu 4 anahtarla ekleyin:
     - `TAMGA_UPLOAD_KEYSTORE_BASE64`
     - `TAMGA_KEYSTORE_PASSWORD`
     - `TAMGA_KEY_ALIAS`
     - `TAMGA_KEY_PASSWORD`
   - Bu 4 secret eklendiğinde `flutter-apk.yml` otomatik olarak gerçek release imzasıyla AAB ve APK üretir ve `diagnostics/signing-mode.txt` dosyasına `release-keystore` yazar.
3. **Gizlilik Politikası ve Data Safety Beyanı:**
   - Tamga Play kendi arka uç (backend) veya bulut depolama sunucusu çalıştırmaz.
   - Kullanıcı verileri yerel SQLite veritabanında tutulur; isteğe bağlı bulut eşitleme yalnızca kullanıcının kendi WebDAV / Google Drive / OneDrive hesabına yazılır.
   - IPTV sağlayıcı şifreleri bulut eşitleme paketine dahil edilmez; bulut erişim belirteçleri Android KeyStore ile şifrelenir.
4. **Mağaza Varlıkları ve Test:**
   - Android TV banner (`1280x720`), telefon + TV ekran görüntüleri, gizlilik politikası URL'si.
   - Internal Testing / Closed Testing test kullanıcı listesi ve gerçek cihaz (TCL 65C735 + Android telefon) doğrulaması.
