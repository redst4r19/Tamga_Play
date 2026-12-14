# Tamga Play V1.4.2

V1.4.2, mevcut V1.3 kaynaklarını ve kullanıcı verisini koruyan bir test sürümüdür. M3U/Xtream, SQLite verisi, dizi→sezon→bölüm gruplaması, favoriler/geçmiş, temalar ve libmpv korunur; Media3 ikinci oynatma yolu olarak kalır.

## Android TV

- Otomatik motor, Android'in `FEATURE_LEANBACK` özelliğini sorgular. Android TV'de Media3, telefonlarda varsayılan olarak libmpv seçilir.
- Poster ve canlı kanal kartı tek bir kumanda odak hedefidir. Kısa OK içeriği açar/önizlemeyi başlatır; yaklaşık 700 ms basılı OK favoriyi değiştirir. Uzun basış kısa OK işlemini ayrıca tetiklemez.
- Canlı kanal listesi ve önizleme aynı Media3 oynatıcısını kullanır. Tam ekrana geçiş yeni oynatıcı açmaz; başka kanal seçilince önceki oynatıcı kapatılır.
- Oynatıcı alt paneli etkileşimden sonra 10 saniye boyunca görünür, sonra gizlenir. Geri önce paneli, canlı önizlemede tam ekranı kapatır. Sağlayıcı formunda D-pad odaklanması metin düzenlemeyi başlatmaz; OK ayrı düzenleme penceresi açar.
- Android TV video yüzeyi kullanılabilir görünüm alanına göre kırpılır. Yeşil/pikselli şeridin donanımdaki kaynağı fiziksel TCL doğrulaması olmadan kesinleştirilemez.

## Altyazı ve görünüm

Media3'te harici SRT/WebVTT dosyaları seçilebilir, açılıp kapatılabilir; dört yazı boyutu, dört renk, arka plan saydamlığı, kenarlık/gölge ve konum cihaz ayarlarında saklanır. Altyazı önizlemesi stil penceresinde gösterilir. Mevcut `video_player` API'si gömülü/HLS altyazı parçalarını listeleyip seçme olanağı vermediğinden bu parçalar kullanılabilir seçenek gibi gösterilmez. libmpv tarafında mevcut altyazı parçası seçimi korunur.

## Derleme ve doğrulama

`flutter pub get`, `flutter analyze`, `flutter test` ve `flutter build apk --release` komutlarını çalıştırın. Android platform proje dosyaları üretildikten sonra `python3 tools/configure_android.py`, TV launcher yapılandırmasını ve Leanback algılama kanalını ekler. Betik eksikse Actions derlemesi başarısız olur.

Actions, V1.4.2 sürümünü/kodunu, Tamga Play etiketini, telefon `LAUNCHER` ve TV `LEANBACK_LAUNCHER` girişlerini, TV banner'ını, ikonu, internet iznini, APK imza bütünlüğünü ve SHA-256 değerini denetler. Başarılı derlemede `Tamga-Play-V1.4.2.apk` artifact olarak sunulur.

## Sınırlar

Actions APK'sı test amaçlıdır. Depoda üretim imzalama sertifikası/GitHub imzalama sırrı bulunmuyor; imza bütünlüğü doğrulaması üretim sertifikası olduğunu kanıtlamaz. Uygulama kimliği ve imza parmak izi her Actions derlemesinde ayrıca raporlanır; mevcut debug imzası Google Play/üretim güncellemesi için güvence değildir. Üretim güncelleme yükleyicisi etkinleştirilmemiştir.

TCL 65C735 ve telefon üzerinde fiziksel doğrulama yapılmadan bu cihazlardaki D-pad, Media3 yüzeyi ve akış uyumluluğu kesin kabul edilmemelidir. Servis bazlı gerçek Top 10 listeleri, gömülü Media3 altyazı track seçimi ve kapsamlı uygulama geneli TV odak denetimi tamamlanmış sayılmaz.
