# Stok Takip

Perakende işletmeler, aktarlar ve marketler için geliştirilmiş **çevrim dışı öncelikli (offline-first)**, barkod ve terazi etiketi destekli Flutter stok, mal kabul ve satış uygulaması.

## Öne Çıkan Özellikler

- **Akıllı Barkod & Terazi Okuma**
  - Kamera (`mobile_scanner`, çevrim dışı ML Kit) ve Bluetooth HID barkod okuyucu desteği.
  - 2 kare doğrulama + 3,5 saniye sabit barkod çift okuma koruması + POS tarzı "dıt" bip sesi ve titreşim.
  - `27` / `28` / `29` önekli EAN-13 terazi etiketlerinden 7 haneli ürün anahtarını ve gramajı (`1,012 kg`) otomatik çözme.
- **KDV Hariç Fiyatlandırma & Otomatik KDV Dökümü**
  - `%0`, `%1`, `%10`, `%20` KDV oranları desteği.
  - Ürün kartında **KDV hariç alış ve satış fiyatı** girişi + canlı KDV dahil önizleme.
  - Satış sepeti, ödeme onayı, gün sonu raporu ve mal kabul fiş/faturalarında **KDV hariç ara toplam**, **oran bazlı KDV kırılımı** ve **KDV dahil genel toplam**.
- **Satış & Kasa Yönetimi**
  - Seri barkod okutma, nakit / kredi kartı seçimi, akıllı fiyat düzleme (`61 -> 60 ₺`, `1.535 -> 1.500 ₺`) ve hızlı indirim butonları (`-1 ₺`, `-5 ₺`, `-10 ₺`).
  - İnternet saati (`TrustedClock`) ile cihaz saatinden bağımsız doğru zaman kaydı.
  - Özelleştirilebilir gün sonu kesim saati (varsayılan `22:00`) veya manuel **"Şimdi Gün Sonu Kapat"**, günlük / 7 günlük / aylık satış ve ürün bazında kg/adet raporları.
- **Mal Kabul & Fiş Geçmişi**
  - Adetli ve kiloluk (terazi) ürünlerde mal kabul, otomatik taslak kaydetme (uygulama kapansa bile kaybolmaz), fiş dip toplamı doğrulama ve tek SQLite transaction ile atomik stok artışı.
- **Evrensel Excel / CSV İçe Aktarma & Tam JSON Yedekleme**
  - Çok sayfalı, çok satırlı başlıklı ve tekrar eden ara başlıklı marka/tedarikçi `.xlsx` ve `.csv` fiyat listelerini otomatik tanır.
  - Etkileşimli **Sütun Eşleştirme & Önizleme** ekranı, KDV dahil/hariç otomatik dönüştürme, Türkçe Excel uyumlu UTF-8 BOM CSV dışa aktarma ve tam veritabanı JSON yedekleme/geri yükleme.
- **Çoklu Cihaz Uyumlu Supabase Senkronizasyonu**
  - Çakışmasız trigger tabanlı stok modeli (`stock_entries` / `sale_items` üzerinden atomik artırım/azaltım).
  - `Range` başlığıyla 1000+ satır sayfalama ve 500'lü paket gönderimi, otomatik arka plan eşitleme ve API üzerinden silme/truncate koruması.
- **Arayüz**
  - Material 3, açık / karanlık / sistem teması, telefon ve tablet uyumlu düzen.

## Kurulum & Çalıştırma

### Gereksinimler
- Flutter SDK (Dart `^3.14.4`)
- Android SDK (APK derlemek için)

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
flutter install
```

## Proje Yapısı

```text
lib/
├── core/        # Barkod doğrulama/stabilizer, dıt sesi, para/KDV, terazi, saat, tema, CSV
├── data/        # SQLite (AppDatabase), repository'ler, CSV/Excel/JSON aktarımı, Supabase sync
├── domain/      # Product, Receipt, StockEntry, Sale, SaleItem, rapor modelleri
└── features/
    ├── product_search/  # Ürün arama, manuel ekleme/düzenleme, kamera ile arama
    ├── sales/           # Satış sepeti, ödeme onayı, gün sonu/haftalık/aylık rapor
    ├── receipt/         # Mal kabul başlangıç, tarama oturumu, satır girişi, fiş geçmişi
    └── data_transfer/   # Excel/CSV sütun eşleştirme, JSON yedekleme, Supabase senkronizasyonu
supabase/
└── schema.sql   # PostgreSQL tabloları, stok trigger'ları ve silme koruması
test/            # Birim ve widget testleri (55 test)
```
