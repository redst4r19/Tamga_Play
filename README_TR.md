# Tamga Play V1.5.2 Beta

V1.5.2 beta, önceki sürümlerin devamıdır; M3U/Xtream sağlayıcıları, SQLite kullanıcı verisi, dizi gruplama ve sezon/bölüm akışı, favoriler/geçmiş/izleme ilerlemesi, temalar, Media3 ve libmpv korunur.

## V1.5.2

- Media3 altyazı parçaları, metin olayları ve parça seçimi aynı ExoPlayer örneğine bağlandı; mevcut gerçek parçalar listelenir ve elle seçilir. Türkçe parça diğerlerinden otomatik olarak tercih edilmez. Media3'ün sunduğu gömülü/HLS metin parçaları desteklenir; yalnız bitmap biçimleri bu metin katmanında çizilmez. Harici SRT/WebVTT ve kayıtlı görünüm biçimi korunur.
- Android TV canlı önizlemesinde kanal logosu ve varsa gerçek şu an/sıradaki EPG bilgisi gösterilir; bulunmayan akış istatistikleri üretilmez. Önizleme/tam ekran aynı Media3 denetleyicisini kullanır, kanal değişince önceki denetleyici kapatılır.
- V1.5.1'deki SmartPlay, odak/kaydırma belleği, tek basışta Geri ve sabit video yerleşimi korunur. TCL'deki yeşil şerit ve kumanda davranışı fiziksel cihazda doğrulanmalıdır.
- Bulut eşitleme, aynı-akış kayıt ve aile profilleri kullanılabilir değildir; kullanılabilir özellikler ücretsizdir ve ödeme/lisans zorlaması yoktur.

Android derlemesi, Media3 1.9.2 kullanan BSD lisanslı `video_player_android` 2.13.0'ın yerel çatallamasını sabitler. Köprü `video_player` ile aynı ExoPlayer örneğindeki gerçek yazı parçalarını ve altyazı olaylarını okur/seçer; ikinci oynatıcı veya sahte parça listesi oluşturmaz. Mevcut altyazı katmanı bu metin olaylarına kayıtlı yazı biçimini uygular. libmpv'nin altyazı yolu korunur.

Kayıtlı altyazı görünümü yoksa arka plan kutusu kapalıdır ve altyazı alt konumda gösterilir. Önceden kaydedilmiş tercihler korunur.

Doğrulanmış Türkiye bölgesi katalog/veri kaynağı bulunmadığından Netflix, Prime Video, HBO Max, Disney+ veya Apple TV+ için özel katalog ya da sıralama gösterilmez. Sağlayıcı kategorilerinin son eklenenler ve cihazdaki yerel oynatma sayısına dayalı listeleri korunur; kategori adları platform kimliğinin kanıtı sayılmaz. “Yerel Tamga Trendleri” global popülerlik iddiası taşımaz.

## Derleme ve doğrulama

GitHub Actions; Flutter analizini ve testleri çalıştırır, `Tamga-Play-V1.5.2.apk` ile `Tamga-Play-Beta.aab` üretir. Uygulama adı/sürümü, telefon ve TV launcher'ları, ikon/banner, INTERNET izni, APK imza bütünlüğü, arm64-v8a içeriği, APK ZIP hizalaması ve okuyucu varsa yerel ELF 16 KiB hizalaması ile checksum'lar denetlenir. Bu kontroller TCL 65C735 ve telefondaki fiziksel testi ikame etmez.

Depoda Android upload-keystore GitHub Actions sırrı bulunmuyor. Bu nedenle üretilen APK/AAB Android debug anahtarıyla imzalanan test çıktılarıdır; Google Play'e yüklemeye veya üretim kullanımına hazır değildir. Workflow imzalama kimlik bilgilerini koda eklemez. Play'e göndermeden önce korumalı GitHub Actions sırları ve açık Gradle release imzalama yapılandırılmalıdır. Mağaza görsellerinin lisans/kaynak geçmişi bağımsız olarak doğrulanmamıştır.

## Gizlilik ve veri

Sağlayıcı adresleri/kimlik bilgileri, içe aktarılan katalog bilgileri, favoriler, izleme geçmişi/ilerlemesi ve tercihler uygulamanın yerel SQLite veritabanında saklanır; sağlayıcı kimlik bilgileri uygulama katmanında şifrelenmez. Sağlayıcı istekleri uygulamadan doğrudan yapılandırılan sağlayıcıya gider; Tamga tarafından işletilen bir servise bu veriler gönderilmez ve analitik/telemetri dışa aktarımı yoktur. IPTV uyumluluğu için şifresiz HTTP'ye izin verilir; mümkün olduğunda HTTPS kullanın. İsteğe bağlı bağlantı tanılaması kullanıcı başlatınca çalışır: DNS/HTTP/API denetimlerini yapılandırılmış sağlayıcıya yapar, Xtream ucunda kimlik doğrulaması yapabilir ve canlı akıştan 1 MiB eşiğine ulaştıktan sonra durur; son parça bu eşiği aşabilir. Sağlayıcı bu istekleri ve cihazın ağ adresini görebilir. Uygulama tanılama raporunu dışa aktarmıyor. Harici altyazı dosyaları oynatma için yerelde okunur, yüklenmez.

Bulut eşitleme, üçüncü taraf depolama hesabı girişi, akış kaydı, isteğe bağlı aile profilleri ve ödeme ile kilitlenen özellikler uygulanmamıştır. Bulut depolama belirteci alınmaz; sağlayıcı kimlik bilgileri kullanıcı tarafından girilir ve yerel SQLite'ta saklanır. Oynatıcı mevcut aynı-akış kayıt hattını doğrulayamadığı için kayıt başlatılmaz; ikinci bir akış isteği yapmak yerine canlı oynatıcıdaki kayıt eylemi devre dışı gösterilir.
