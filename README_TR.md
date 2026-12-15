# Tamga Play V1.5.1 Beta

V1.5.1 beta, mevcut V1.4.2/V1.5.0 geliştirmesinin devamıdır; M3U/Xtream sağlayıcıları, SQLite kullanıcı verisi, dizi gruplama ve sezon/bölüm akışı, favoriler/geçmiş/izleme ilerlemesi, temalar, Media3 ve libmpv korunur.

## Bu sürüm

- SmartPlay motor tercihi platform, TV/elde taşınan cihaz sınıfı ve medya türüne göre ayrı saklanır. Otomatik seçim mevcut Android TV/telefon politikasını kullanır; libmpv'ye otomatik geçiş yalnız tanınabilir MediaCodec çözücü hatasında yapılır. Genel HTTP/kaynak hataları motor değişikliği tetiklemez.
- Canlı TV önizlemesi tek Media3 denetleyicisi kullanır. Bir kanalda kısa OK önizlemeyi başlatır; aynı kanalda tekrar kısa OK tam ekrana geçirir. Geri, kategori/kanal/listedeki konum korunarak önizlemeye döner. Kanal değişiminde önceki denetleyici kapatılır.
- Gezinme, sağlayıcı/bölüm/liste başına odaklı öğeyi ve kaydırma konumunu saklar. Hatırlanan öğe artık yoksa ekran olağan gezinme akışını korur.
- Video sabit, kırpılmış görünüm alanında tutulur; oynatıcı kontrolleri video yerleşimini değiştirmeden üst katmanda görünür. Bu bir yerleşim düzeltmesidir, TCL'deki yeşil şeridin kesin çözüldüğü iddiası değildir; fiziksel doğrulama gerekir.
- Özellik kullanılabilirliği için küçük bir kayıt tablosu eklendi. Mevcut özellikler ücretsizdir; bulut eşitleme ve akış kaydı henüz uygulanmamıştır. Ödeme/lisans zorlaması yoktur.
- Oynatma motoru tercihi oynatıcı içi Cinema denetimlerinden kaldırılıp Ayarlar'da bırakılmıştır. Fiziksel geri tuşu bir basışta bir kez işlenir; tam ekran canlı önizlemeden çıkınca hatırlanan kanala odak geri yüklenir.

Android derlemesi, Media3 1.9.2 kullanan BSD lisanslı `video_player_android` 2.13.0'ın küçük yerel çatallamasını sabitler. Köprü, `video_player` ile aynı ExoPlayer örneğindeki gerçek yazı altyazısı parçalarını ve altyazı olaylarını okur/seçer; ikinci oynatıcı ya da sahte parça listesi yoktur. Media3'ün sunduğu gömülü/HLS yazı parçaları desteklenir. Bu katman metin gösterdiğinden yalnız bitmap içeren altyazı biçimleri listelenmez. Türkçe tercihi seçilebilir; mevcut harici SRT/WebVTT görünümü ve kayıtlı biçim ayarları, ayrıca libmpv'nin altyazı akışı korunmuştur.

## Derleme ve doğrulama

GitHub Actions; Flutter analizini ve testleri çalıştırır, `Tamga-Play-V1.5.1.apk` ile `Tamga-Play-Beta.aab` üretir. Uygulama adı/sürümü, telefon ve TV launcher'ları, ikon/banner, INTERNET izni, APK imza bütünlüğü, arm64-v8a içeriği, APK ZIP hizalaması ve okuyucu varsa yerel ELF 16 KiB hizalaması ile checksum'lar denetlenir. Bu kontroller TCL 65C735 ve telefondaki fiziksel testi ikame etmez.

Depoda Android upload-keystore GitHub Actions sırrı bulunmuyor. Bu nedenle üretilen APK/AAB Android debug anahtarıyla imzalanan test çıktılarıdır; Google Play'e yüklemeye veya üretim kullanımına hazır değildir. Workflow imzalama kimlik bilgilerini koda eklemez. Play'e göndermeden önce korumalı GitHub Actions sırları ve açık Gradle release imzalama yapılandırılmalıdır. Mağaza görsellerinin lisans/kaynak geçmişi bağımsız olarak doğrulanmamıştır.

## Gizlilik ve veri

Sağlayıcı adresleri/kimlik bilgileri, içe aktarılan katalog bilgileri, favoriler, izleme geçmişi/ilerlemesi ve tercihler uygulamanın yerel SQLite veritabanında saklanır. Sağlayıcı istekleri uygulamadan doğrudan yapılandırılan sağlayıcıya gider; Tamga tarafından işletilen bir servise bu veriler gönderilmez ve analitik/telemetri dışa aktarımı yoktur. İsteğe bağlı bağlantı tanılaması kullanıcı başlatınca çalışır: DNS/HTTP/API denetimlerini yapılandırılmış sağlayıcıya yapar, Xtream ucunda kimlik doğrulaması yapabilir ve canlı akıştan en fazla 1 MiB örnek indirebilir. Sağlayıcı bu istekleri ve cihazın ağ adresini görebilir. Uygulama tanılama raporunu dışa aktarmıyor. Harici altyazı dosyaları oynatma için yerelde okunur, yüklenmez.

Bulut eşitleme, üçüncü taraf depolama hesabı girişi, akış kaydı ve ödeme ile kilitlenen özellikler uygulanmamıştır.
