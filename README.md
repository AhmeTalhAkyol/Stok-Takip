# Stok Takip

Perakende işletmeler, aktarlar ve marketler için geliştirilmiş **çevrim dışı öncelikli (offline-first)**, barkod ve terazi etiketi destekli Flutter stok, mal kabul ve satış uygulaması.

> **Son Sürüm:** [`v1.2.1`](https://github.com/AhmeTalhAkyol/Stok-Takip-Releases/releases/latest) — Android APK ve Windows Masaüstü (`.exe` / `.zip`) indirmeleri public [Stok-Takip-Releases](https://github.com/AhmeTalhAkyol/Stok-Takip-Releases/releases) deposundan yayınlanır ve uygulama içi otomatik güncelleyici ile cihazlara ulaşır.

## Öne Çıkan Özellikler

- **Akıllı Barkod & Terazi Okuma**
  - Kamera (`mobile_scanner`, çevrim dışı ML Kit) ve Bluetooth HID barkod okuyucu desteği; `EAN-13`, `EAN-8`, `UPC-A` (12 haneli ithal ürünler), `Code128` ve `QR` desteği.
  - 2 kare doğrulama + 3,5 saniye sabit barkod çift okuma koruması + POS tarzı "dıt" bip sesi ve titreşim.
  - `27` / `28` / `29` önekli EAN-13 terazi etiketlerinden 7 haneli ürün anahtarını ve gramajı (`1,012 kg`) otomatik çözme.
  - **Barkodsuz ürün & barkod düzenleme:** Yeni ürün eklerken tek tıkla çakışmayan sıralı mağaza içi kod (`200001`, `200002`, ...) üretme ve mevcut ürün barkodlarını (stok ve geçmiş kayıtları koruyarak) düzenleme.
- **KDV & Fiyatlandırma Yönetimi**
  - `%0`, `%1`, `%10`, `%20` KDV oranları desteği.
  - Ürün ekleme ve düzenlemede doğrudan **KDV dahil satış fiyatı** girişi + otomatik KDV ayrıştırma ve kâr marjı gösterimi.
  - **Toplu Fiyat Güncelleme** (marka/arama filtresiyle yüzde zam/indirim ve 1/5/10 ₺ yuvarlama) ve **Ürün Fiyat Geçmişi** grafiği.
- **Satış & Kasa Yönetimi**
  - Seri barkod okutma, isimle ürün arama, barkodsuz kiloluk ürünlerde **gram veya fiyat (₺) üzerinden** satış girişi, **sepetteki satırları düzenleme** (miktar/ağırlık, birim fiyat, KDV, silme), **sepet bekletme (askıya alma)**, nakit / kredi kartı seçimi, akıllı fiyat düzleme (`61 -> 60 ₺`, `1.535 -> 1.500 ₺`) ve hızlı indirim butonları (`-1 ₺`, `-5 ₺`, `-10 ₺`).
  - **Kısmi ve tam satış iptal/iade** (iade edilen stoklar otomatik geri eklenir, raporlar güncellenir).
  - İnternet saati (`TrustedClock`) ile cihaz saatinden bağımsız doğru zaman kaydı.
  - Özelleştirilebilir gün sonu kesim saati (varsayılan `22:00`) veya manuel **"Şimdi Gün Sonu Kapat"**, günlük / 7 günlük / aylık satış, ürün bazında kg/adet, **Giderler & Masraflar** (kira, maaş, elektrik, yemek, günlük ihtiyaç vb.), giderler sonrası **ay sonu net kâr** raporları ve **tek tıkla WhatsApp / metin paylaşımı**.
- **Mal Kabul, SKT & Fiş/Fatura Yönetimi**
  - Adetli ve kiloluk (terazi) ürünlerde mal kabul, otomatik taslak kaydetme (uygulama kapansa bile kaybolmaz), fiş dip toplamı doğrulama ve tek SQLite transaction ile atomik stok artışı.
  - **Fiş/fatura fotoğrafı** ekleme (PNG/WebP/JPEG format tespiti, masaüstünde otomatik boyut küçültme + `AppData/receipt_photos` depolama ve Supabase Storage senkronizasyonu), onaylanan fiş/fatura başlık ve satır düzeltme, **Admin fiş/fatura silme** (stokları otomatik geri düşerek), aylık filtreleme ve **Tedarikçi Özeti**.
  - **SKT (Son Kullanma Tarihi) takibi**, yaklaşan/geçmiş SKT uyarıları, düşen/biten stok filtresi ve **Stok Düzeltme Geçmişi** (sayım/fire).
- **Evrensel Excel / CSV İçe Aktarma & Tam JSON Yedekleme**
  - Çok sayfalı, çok satırlı başlıklı ve tekrar eden ara başlıklı marka/tedarikçi `.xlsx` ve `.csv` fiyat listelerini otomatik tanır.
  - Etkileşimli **Sütun Eşleştirme & Önizleme** ekranı, KDV dahil/hariç otomatik dönüştürme, Türkçe Excel uyumlu UTF-8 BOM CSV dışa aktarma ve tam veritabanı (ürünler, fiş/fatura, satışlar ve giderler dahil) JSON yedekleme/geri yükleme (geri yükleme sonrası otomatik bulut senkronizasyonu).
- **Çoklu Cihaz Uyumlu Supabase Senkronizasyonu**
  - Çakışmasız trigger tabanlı stok modeli (`stock_entries`, `sale_items`, `stock_adjustments` üzerinden atomik artırım/azaltım) ve kirli kayıt (`is_dirty`) çakışma koruması.
  - `Range` başlığıyla 1000+ satır sayfalama ve 500'lü paket gönderimi, otomatik arka plan eşitleme, buluttan silinen ürünlerin diğer cihazlardan otomatik temizlenmesi, çakışmasız barkod değişikliği senkronu ve API üzerinden silme/truncate koruması.
- **Arayüz, Roller & Güncelleme**
  - **Supabase Auth, RLS & Rol Bazlı Erişim (`pending` / `cashier` / `admin` / `owner`):** E-postasız kullanıcı adı + şifre ile giriş/kayıt, yeni hesaplar için yönetici onay ekranı (`PendingApprovalScreen`) ve uygulama içi **Kullanıcılar & Roller** yönetim ekranı. Kasiyer modunda alış fiyatları, kâr marjları, net kâr, mal kabul, ürün ekleme/düzenleme ve yönetim araçları hem arayüzde hem de PostgreSQL RLS politikalarıyla sınırlandırılır; satış, gün sonu özeti ve kısmi/tam iade açıktır. Supabase yapılandırılmamışsa uygulama tam yetkili çevrim dışı modda çalışır.
  - Material 3, açık / karanlık / sistem teması, Android telefon, tablet ve **Windows masaüstü (`.exe`)** uyumlu düzen (`sqflite_common_ffi` yerel veritabanı + USB/Bluetooth barkod okuyucu).
  - **Uygulama İçi Otomatik Güncelleme:** Public `Stok-Takip-Releases` GitHub Releases üzerinden yeni sürüm kontrolü ve ana ekran üst çubuğunda tek tıkla **Güncelle** butonu; Android'de (`.apk`) ve Windows'ta (`.zip`, Türkçe/özel karakterli yol ve otomatik UAC yönetici izni destekli) tek tıkla indirme, otomatik kurulum/yeniden başlatma ve geçici dosya temizliği.

## Kurulum & Çalıştırma

### Gereksinimler
- Flutter SDK (Dart `^3.14.4`)
- Android SDK (APK derlemek için)
- Visual Studio C++ Build Tools (Windows `.exe` derlemek için)

### Yerel Çalıştırma & Testler

```bash
flutter pub get
flutter test
flutter analyze --no-fatal-infos
```

### Supabase Kurulumu

1. Supabase SQL Editor'de [supabase/schema.sql](supabase/schema.sql) dosyasını çalıştırın.
2. Proje kökünde `.gitignore` içindeki yerel `supabase.env.json` dosyasını oluşturun:

```json
{
  "SUPABASE_URL": "https://<proje-ref>.supabase.co",
  "SUPABASE_ANON_KEY": "<anon-key>"
}
```

3. Bağlantı bilgilerini gömülü hâlde derleyip cihaza yükleyin:

```bash
flutter build apk --release --dart-define-from-file=supabase.env.json
flutter build windows --release --dart-define-from-file=supabase.env.json
```

## Proje Yapısı

```text
lib/
├── core/        # Barkod doğrulama/stabilizer, dıt sesi, para/KDV, terazi, saat, tema, roller, fotoğraf, CSV, güncelleme
├── data/        # SQLite (AppDatabase), repository'ler, CSV/Excel/JSON aktarımı, Supabase Auth & Sync
├── domain/      # Product, Receipt, StockEntry, Sale, SaleItem, Expense, SKT/tedarikçi/rapor modelleri
└── features/
    ├── auth/            # AuthGate, kullanıcı adı/şifre giriş-kayıt, onay bekleme ve Kullanıcılar & Roller yönetimi
    ├── product_search/  # Ürün arama, düzenleme, toplu fiyat güncelleme, SKT uyarıları, stok düzeltme geçmişi
    ├── sales/           # Satış sepeti, bekletme, ödeme onayı, kısmi/tam iade, gün sonu/haftalık/aylık rapor
    ├── expenses/        # Gider/masraf girişi (kira, maaş, fatura, günlük ihtiyaç) ve aylık özet
    ├── receipt/         # Mal kabul başlangıç, tarama oturumu, satır girişi, fiş/fatura geçmişi, tedarikçi özeti
    ├── price_history/   # Ürün alış fiyatı geçmişi grafiği ve kronolojik liste
    └── data_transfer/   # Excel/CSV sütun eşleştirme, JSON yedekleme, Supabase senkronizasyonu
supabase/
└── schema.sql   # PostgreSQL tabloları, stok/iptal trigger'ları, RLS politikaları ve silme koruması
test/            # Birim ve widget testleri (111 test)
```
