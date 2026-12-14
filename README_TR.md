# Tamga Play V1.4.1

V1.4.1, mevcut V1.3 kaynaklarını ve kullanıcı verisini koruyan bir test sürümüdür. M3U/Xtream sağlayıcıları, SQLite verisi, dizi→sezon→bölüm gruplaması, favoriler/geçmiş, temalar ve libmpv oynatımı korunur; Media3 ikinci motor olarak eklenmiştir.

## Android TV ve oynatıcı

- Otomatik motor, Android'in `FEATURE_LEANBACK` sistem özelliğini yerel kanal üzerinden sorgular. Android TV'de Media3, telefonlarda mevcut libmpv yolu seçilir. Motor seçimi yerel SQLite ayarıdır; oynatma sırasında motor değiştirilebilir.
- TV kumandası için oynatıcı kontrolleri tek, odaklanabilir alt paneldedir. İlk Geri paneli kapatır; sonraki Geri oynatıcıdan çıkar. Sağlayıcı formunda alan seçimi ile düzenleme ayrıdır; OK düzenleme penceresini açar ve kapanınca odak alana döner.
- Açılış ekranı sağlayıcı seçme/ekleme, bağlantı tanılama, ayarlar ve Android'de çıkış seçeneklerini sunar. Sağlayıcı seçimi yerel olarak hatırlanır.
- Bağlantı tanılama DNS süresi, kaynak erişimi, Xtream API yanıtı ve en fazla 1 MiB / 15 saniyelik akış örneği ölçer. DNS zamanı indirme hızı olarak sunulmaz.

## Derleme ve doğrulama

`flutter pub get`, `flutter analyze`, `flutter test` ve `flutter build apk --release` komutlarını çalıştırın. Android platform proje dosyaları üretildikten sonra `python3 tools/configure_android.py` Android TV launcher yapılandırmasını ve Leanback algılama kanalını ekler. GitHub Actions bu yapılandırmayı otomatik uygular; betik eksikse derleme başarısız olur.

İş akışı V1.4.1 için sürüm/kodunu, Tamga Play etiketini, telefon `LAUNCHER` ve TV `LEANBACK_LAUNCHER` girişlerini, TV banner'ını, ikonu, internet iznini, APK imza geçerliliğini ve SHA-256 değerini denetler. Başarılı derlemede `Tamga-Play-V1.4.1.apk` Actions artifact'i olarak yayımlanır.

## Sınırlar

Actions artifact'i test amaçlıdır; depoda üretim imzalama sertifikası/GitHub imzalama sırrı bulunmuyor. İmza bütünlüğü kontrolü, uygulamanın Android tarafından imzalı bulunmasını doğrular; sertifikanın üretim sertifikası olduğunu kanıtlamaz. Üretim sürümü, güncelleme yükleyicisi veya sertifika eşleştirmesi bu dalda etkinleştirilmemiştir.

Media3 gömülü altyazı parçası seçimini sunmuyor; harici altyazı desteği vardır. Servis bazlı gerçek Top 10 listeleri, tam uygulama TV odak denetimi ve gerçek TCL/telefon testleri tamamlanmamıştır. Donanım doğrulaması hedef cihazlarda ayrıca yapılmalıdır.
