# Kuyruk

Kuyruk, Mac’te topladığın görevleri sırayla ChatGPT Desktop’a veya Tailscale üzerindeki CachyOS ve mac-lab modellerine yönlendirir. Her göreve bir proje ve birden fazla kategori atayabilirsin. Görevler, gönderim geçmişi ve limit saatleri Mac’te saklanır.

## İlk kullanım

1. Önceki Sıra sürümü açıksa menüsünden çık. Paketi açıp **Kuyruk.app** dosyasını **Uygulamalar** klasörüne taşı. Apple Silicon için derlenen uygulama macOS 14 ve üzerini destekler. Swift kaynak kodu pakettedir.
2. Birleşik ChatGPT Desktop’ta hesabına giriş yap. Kuyruk’ta **Limitler ve bağlantı → İzin ayarlarını aç** üzerinden macOS’un Erişilebilirlik listesinde Kuyruk’u etkinleştir.
3. Aynı ekranda bir hedef seçip **Bağlantıyı sına** düğmesine bas. Deneme, hedef modda boş sohbet açar ve yazı alanını doğrular.
4. **Yeni görev** veya **⌘N** ile görev metnini yaz. Hedefi, projeyi ve kategorileri seç. Görevi **⌘↩** ile kaydet.
5. **Sıradakini gönder** tek görevi başlatır. **Başlat** ise otomatik gönderimi açar. Yeni kurulumda kuyruk duraklatılmıştır.

Örneğin “Rakiplerin çevrimdışı RAG özelliklerini karşılaştır” görevini yazıp **ChatGPT Work** modunu seç. **Proje seç** alanından ilgili ChatGPT projesini seçip **Araştırma** kategorisini ekleyebilirsin.

## Kuyruk ve projeler

- Üç hedef ortak bir gönderim sırası kullanır. Bir görevin **…** menüsünden sırasını değiştirebilirsin. Arama, proje ve kategori filtreleri yalnızca görünümü değiştirir.
- Kuyruk, ChatGPT’ye gönderilen her görev için yeni bir sohbet açar. Bir görevin teslimi doğrulanınca sonraki görev başlayabilir. **Görev geçmişi** masaüstüne gönderilen görevleri ve yerelde tamamlanan işleri gösterir.
- Pencereyi kapattığında uygulama menü çubuğunda çalışır. **Limitler ve bağlantı** ekranında oturum açıldığında başlatmayı seçebilirsin. Tamamen çıkarsan gönderim, Kuyruk yeniden çalıştığında devam eder. Mac uykudayken veya kilitliyken gelen saat, uyanma ve kilit açma sonrasında işlenir.

### ChatGPT’deki mevcut projeleri seçme

**Yeni görev → Proje seç** ekranında proje adını veya klasör yolunu ara. **Projeler ve kategoriler** ekranında da aynı listeleri yenileyebilir ve bir projeye atanan görevleri görebilirsin.

| Projenin kaynağı | Nasıl görünür? | Kullanılabilen hedefler |
| --- | --- | --- |
| ChatGPT hesabı | Erişilebilirlik izni varsa proje seçimini ilk açtığında etkin hesabın listesi okunur. **ChatGPT’den yenile** ile değişiklikleri alabilirsin. Okunan liste Mac’te saklanır. | Chat ve Work |
| Bu Mac’teki ChatGPT Desktop projeleri | Kuyruk açılırken Desktop’ın yerel proje kaydından ad, klasörler, sabitleme bilgisi ve sıra okunur. **Yerel listeyi yenile** ile tekrar yüklenebilir. | Codex ve Work |
| Kuyruk’ta oluşturulan projeler | **Yeni Kuyruk projesi** ile oluşturulur. İsteğe bağlı olarak Codex çalışma klasörü bağlanabilir. | Üç mod |

Bir Desktop projesi seçtiğinde Kuyruk yeni sohbetteki proje bağlamını gönderimden önce doğrular. Kimliği ayırt edilemeyen, silinen veya erişimi kaldırılan bir proje için görev bekler. Önceden kaydettiğin yerel düzenleme projeleri ve kategoriler kendi adlarıyla kullanılmaya devam eder.

## Tailscale ile yerel model çalıştırma

**Yerel modeller** ekranında cihazı seçip **Yenile** düğmesine bas. Kuyruk diski o cihazın üzerinde tarar. Listede model adı, biçimi, dosya yolu, boyutu ve bulunan çalıştırma motoru görünür. Son başarılı okuma tarihi Mac’te saklanır. Cihaza ulaşılamadığında önceki listeyi bu tarihle görürsün.

| Cihaz | SSD | Varsayılan bağlantı |
| --- | --- | --- |
| CachyOS | kingston-data | Mac’in SSH yapılandırmasındaki **cachyos**. Linux’ta disk etiketi ve olağan bağlama noktaları aranır. |
| mac-lab | kioxia-data | **mac-lab** üzerinden **/Volumes/kioxia-data** |

İki uçta da Tailscale açık olmalı. Mac’teki OpenSSH istemcisi, kayıtlı anahtarla cihazda oturum açabilmeli. İlk bağlantıda sunucu anahtarını Terminal’de doğrula. Kuyruk parola saklamaz. **Bağlantı ayarları** ekranından MagicDNS adı veya SSH takma adı, bağlama noktası, uzak Python 3 yorumlayıcısı, llama-server yolu ve model hizmeti portları değiştirilebilir. Özel bir vLLM veya MLX ortamın varsa ilgili Python’un tam yolunu gir.

### Kuyruk’tan başlat

1. **Yerel modeller** ekranında bir satırda **Görev oluştur** düğmesine bas. Mevcut bir görevi düzenlerken **Yerel model seç** ile de model atayabilirsin.
2. Görev metnini yaz, istersen proje ve kategori seç. Yerel çalıştırmada modele görev metni gider. Projedeki dosyalardan gereken bağlamı görev metnine ekleyebilirsin.
3. Sonucu ChatGPT’de de kullanmak istiyorsan **Görevi ve yerel yanıtı ChatGPT projesine aktar** seçeneğini açıp hedef modu ve projeyi seç. Böylece hem görev metni hem de üretilen yanıt seçtiğin sohbete gönderilir.
4. Görev sıranın başına geldiğinde **Sıradakini çalıştır** ile başlat veya otomatik kuyruğu aç. Yanıtı **Görev geçmişi → Görevi görüntüle** ekranında okuyabilirsin. ChatGPT aktarımı limitte bekliyorsa yanıt bekleyen görevin ayrıntılarında da görünür.

Yerel hesaplama, sıra başındaki görev için masaüstü kotasından bağımsızdır. Kuyruk, yanıtı kaydettikten sonra ChatGPT aktarımına geçer. Limit, yeniden deneme veya uygulamanın yeniden açılması kaydedilmiş yanıtı tekrar kullanır. İstemi veya seçilen modeli değiştirmek yeni bir hesaplama başlatır. SSH bağlantısı geçici olarak kesilirse otomatik kuyruk bir dakika sonra yeniden dener. Kuyruk sırası tüm cihazlar için ortaktır.

### ChatGPT Desktop sohbetinden çağır

Önce Kuyruk.app’i kullanacağın konuma taşı. **Yerel modeller → ChatGPT Desktop içinden yerel model çağır → Desktop eklentisini kur** ile kişisel Kuyruk eklentisini kaydet. Yeni bir yerel sohbet açıp `@` ile **Kuyruk Yerel Modeller** seç. Örneğin şöyle yazabilirsin.

> CachyOS üzerindeki kingston-data diskinde çalıştırılabilir modelleri listele. Seçtiğim modele vereceğim metni özetlet ve ürettiği yanıtı burada göster.

Eklenti `list_models` ile o andaki envanteri okur, `run_model` ile seçtiğin bilgisayarda bir iş başlatır, `get_model_result` ile yanıtı sohbete getirir. Uzun süren bir model yüklemesinde aynı iş kimliğiyle sonucu tekrar okuyabilirsin. Bu işler Mac’te `~/Library/Application Support/Sira/lab-jobs` altında tutulur. Yedi günden eski sonuçlar yeni iş başlatıldığında temizlenir.

Yerel Codex için alternatif kurulum **MCP ile bağlan → Codex MCP bağlantısını ekle** yoludur. STDIO komutunu da aynı menüden kopyalayabilirsin. Eklentinin bir sohbette görünmesi o sohbetin yerel araç desteğine ve çalışma alanının izinlerine bağlıdır. Normal Chat veya Work sohbetine sonuç aktarmak için yukarıdaki görev aktarımını kullan. ChatGPT’den çağrıldığında araca verilen metin ve dönen yanıt sohbet bağlamının parçası olur.

### Disk biçimleri ve çıkarım motorları

| Diskteki model | Çalıştırma yolu |
| --- | --- |
| GGUF ve parçalı GGUF | Aynı dosyayı sunan yerel OpenAI uyumlu hizmet veya cihazdaki llama-server |
| Hugging Face / safetensors | Aynı dizini bildiren yerel hizmet, uygun Apple Silicon modelleri için MLX LM veya kurulu vLLM |
| Ollama | SSD’deki manifest ve ağırlık ile cihazdaki Ollama kaydı eşleştirilir. Sohbet yeteneği bildiren yerel modeller seçilebilir. |
| LoRA, embedding, eksik parçalar | Dosyalar ve durumları envanterde görünür. Metin görevi için uygun bir model seçilir. |

Her iki cihazda Python 3 gerekir. Model hizmetleri cihazın kendi loopback adresinden çağrılır. Ollama için 11434, OpenAI uyumlu hizmetler için 8000, 8080 ve 1234 varsayılandır. Kuyruk gerektiğinde kurulu llama-server veya vLLM ile seçilen dosyadan geçici bir yerel sunucu başlatır ve iş sonunda kapatır. Ağırlıklar SSD’de kalır. Modeli yükleyebilmek için gereken bellek ve mimari desteği çıkarım motoruna bağlıdır.

## Limit yenilendiğinde

| Hedef | Yenilenme nasıl belirlenir? |
| --- | --- |
| Codex | Codex CLI oturumundan kullanım pencereleri okunur. Birden fazla pencere doluysa en geç yenilenecek pencere beklenir. Gönderim öncesi hesap yeniden kontrol edilir. |
| ChatGPT Chat ve ChatGPT Work | Gönderim sırasında erişilebilir bir limit uyarısı görülürse, desteklenen Türkçe veya İngilizce süre ve saat ifadeleri işlenir. Saat belirsizse **Saat belirle** üzerinden ChatGPT’nin gösterdiği tarih ve saati gir. |
| Tüm hedefler | Aynı tarih ve saati üç hedefe de uygulayabilirsin. **Başlat** açıkken sıranın başındaki iş, bekleme süresi dolduğunda yeniden denenir. |

Codex CLI ile Desktop’ta aynı hesabı kullan. Hesabın ilk kota sorgusuna yanıt vermediği durumda Kuyruk masaüstündeki uyarıları izler. Daha önce dolu olduğu bilinen bir kotanın yenilendiği doğrulanamazsa uygulama bekler ve hesap bilgisini iki dakika arayla kontrol eder.

## Gönderim denetimi

Kuyruk gönderirken ChatGPT’yi öne getirir. Modu ve yazı alanını doğrular, görev metnini geçici olarak panoyla yapıştırır, ardından yazı alanının yanındaki **Gönder** düğmesine basar. Bu arada panoyu değiştirmediysen önceki içeriği geri yükler. Klavye kısayollarını özelleştirdiysen ChatGPT’nin mod değiştirme ve yeni sohbet kısayollarını varsayılan ayarlarına döndürmek gerekebilir. Masaüstü denetimleri Türkçe ve İngilizce etiketleri tanır.

Bir gönderimin sonucu belirsizse **Görev kuyruğu** ilgili satırda durumu gösterir. Sohbeti kontrol edip **Gönderilmiş olarak işaretle** veya **Kontrol ettim, sıraya al** seçeneğini kullan. Uygulama gönderim sırasında kapanırsa aynı kontrol yeniden açıldığında da yapılır.

Görev verileri `~/Library/Application Support/Sira/queue.json` dosyasında bulunur. Kuyruk, önceki sürümün uygulama kimliğini ve veri konumunu kullanarak kayıtlı görevleri, projeleri ve kategorileri açar. Codex kota sorgusu masaüstü uygulamasıyla gelen veya yerel olarak kurulu Codex CLI’ı kullanır.

Bu sürümdeki masaüstü bağlantısı ChatGPT Desktop içindir. Claude Desktop sonraki sürümler için planlanmıştır. Gönderim ve proje keşfi, Swift projesindeki `DesktopSending` arayüzü üzerinden sağlanır.

## Uygulamayı güncelleme

**Kuyruk → Güncellemeleri denetle…** veya **Limitler ve bağlantı → Güncellemeler** üzerinden kurulu sürümü ve son denetimi görebilirsin. Otomatik indirme başlangıçta açıktır. Kuyruk açılışta ve çalışırken dört saatte bir özel `aserdargun/kuyruk-macos` deposunun `updates` dalını okur. Bu Mac’te hesabın GitHub CLI, macOS Git kimlik bilgileri veya doğrulanmış GitHub SSH bağlantısıyla depoyu okuyabilmelidir.

Daha yüksek derleme numarası yayımlandığında Kuyruk paketi indirir. İndirdiği dosyanın SHA-256 özetini, paket içindeki uygulamanın imzasını, kimliğini ve sürümünü denetler. **Sürüm numarasını taşıyan yükleme düğmesi** macOS Yükleyici’yi açar. Görev sürerken düğme bekler. Görevlerin ve laboratuvar ayarların kullanıcı hesabının Uygulama Desteği klasöründe saklanır.

### Yeni sürüm yayımlama

`main` dalına yeni sürüm numarasıyla gönderilen `Resources/Info.plist` değişikliği, GitHub Actions üzerinde Apple Silicon derlemesini başlatır. Testler ve gerçek kurulum paketinin indirme kontrolü geçince `updates` dalı ile GitHub sürümü yayımlanır. Yerel Mac’ten elle yayım için de aşağıdaki komut kullanılabilir.

`Resources/Info.plist` içindeki sürümü ve artan `CFBundleVersion` değerini güncelle. Testleri çalıştırıp kaynak değişikliklerini `main` dalına commit et. Apple Silicon Mac’te şu komut kurulum paketini oluşturur ve kaynak koduyla güncelleme kanalını birlikte yayımlar.

```bash
python3 scripts/release.py dist/update --push
```

`--push` seçeneğini çıkarırsan yayın yerel `updates` dalında hazırlanır. Aynı kaynak commit’i için hazırlanan paket sonraki çalıştırmada yeniden kullanılır. Kanalın iki dosyası `latest.json` ve `Kuyruk.pkg` olarak yayımlanır.

## Kaynaktan derleme

Xcode araçları kurulu bir Mac’te, bu dosyanın bulunduğu klasörde çalıştır.

```sh
swift test
python3 -m unittest discover -s Tests/LabTests
python3 -m unittest discover -s Tests/UpdateTests
./scripts/build-app.sh
```

Derlenen uygulama `dist/Kuyruk.app` yolunda oluşur. Projeyi Xcode’da açmak için `Package.swift` dosyasını açabilirsin.

## Desktop entegrasyonunun belgeleri

- Mod kısayolları ve yerel proje bağlantıları. [ChatGPT Desktop komutları](https://learn.chatgpt.com/docs/app/commands)
- Bulut ve yerel projelerde sohbet başlatma. [ChatGPT projeleri](https://learn.chatgpt.com/docs/projects?surface=app)
- Hesap kota pencereleri ve yenilenme zamanları. [Codex App Server](https://learn.chatgpt.com/docs/app-server)

- Yerel Desktop eklentilerinin kurulumu. [ChatGPT eklenti paketleme](https://developers.openai.com/plugins/build/plugins)
- Yerel STDIO sunucularının kaydı. [MCP bağlantıları](https://learn.chatgpt.com/docs/extend/mcp)
