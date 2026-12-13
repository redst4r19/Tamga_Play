# Tamga Play V1.2 düzeltme paketi

Kaynak: kullanıcının gönderdiği `TAMGA_PLAY_SOURCE.txt` V1.1 kodu. Eski çalışan V1.1 dalını koruyun.

- Android görünen adı **Tamga Play**, APK adı **Tamga-Play-V1.2.apk**.
- Launcher ikonu kullanıcı görselinden üretilmiştir. TV banner da aynı görseldendir.
- Telefon `LAUNCHER` ve TV `LEANBACK_LAUNCHER` korunur. Android TV banner ve optional touchscreen tanımlanır.
- TV'de giriş alanları normal TextField yerine odaklanabilir ListTile olarak görünür. OK ile ayrı düzenleme penceresi açılır; Tamam ile kapanır. Telefon TextField kullanmaya devam eder.
- V1.1'in `series.dart`, SQLite gruplama, kategori ve bölüm mantığı değiştirilmedi.
- 10 renk teması Ayarlar > Görünüm > Tema seçimi üzerinden seçilebilir, SQLite'da saklanır.
- Var olan ana seçim ekranı ve IPTV bağlantısı korunur.

## Kullanım
1. `tamga-play-v1` dalından `tamga-play-v1.2` dalı oluşturun veya geliştirme dalına yükleyin.
2. ZIP içindeki tüm dosyaları **klasör yapısını koruyarak** yükleyin; eski workflow dosyasını da değiştirin.
3. Actions'da yeni derleme çalışsın. `flutter analyze`, `flutter test` ve APK adlandırma kontrolleri çalışacaktır.
4. Başarılıysa Artifacts > Tamga-Play-V1.2 içindeki APK'yı indirin.

## Sınırlar
Flutter SDK bu ortamda mevcut değil; APK ve gerçek TV testi yapılamadı. Google TV ana ekranda görünürlük cihaz ve launcher davranışına bağlıdır. Yeni sürümün Android imzası farklıysa mevcut uygulamanın üzerine kurulmayabilir. Verileri yedekleyin.
