# Güvenli Bebek Kamera (v1.2)

Flutter tabanlı, sunucusuz (WebRTC + QR eşleştirme) Android bebek kamerası.

**Hedef cihaz:** Android 13+ (Redmi Note 12 Pro / MIUI test edildi)

## Ne değişti? (hata düzeltmeleri)

| Sorun | Çözüm |
|-------|--------|
| ICE adayları toplanmadan QR üretiliyordu → bağlantı çoğu zaman başarısız | ICE gathering complete bekleniyor |
| MIUI arka planda uygulamayı öldürüyordu | Ön plan servisi + bildirim + wake lock |
| Tek STUN, zayıf ağ desteği | Birden fazla STUN sunucusu |
| Hata mesajları belirsizdi | Türkçe, anlaşılır durum mesajları |
| QR çok uzun / okunmuyordu | Kopyala-yapıştır yedek yolu eklendi |
| İzinler yetersiz / kalıcı red | Ayarlara yönlendirme + POST_NOTIFICATIONS |

## v1.2
- Eşleştirme kodu sıkıştırıldı (QR'a sığar); eski kodlarla uyumsuz, iki telefona da yeni APK kurun.
- Yanıt okutulurken kamera serbest bırakılır.
- Ön plan servisi manifest'e eklendi.
- İzleyiciden: kamera aç/kapat, fener, ön/arka, konuş.

## Derleme

GitHub Actions: `main` / `master` dalına push veya **workflow_dispatch** → Actions → Artifacts → APK indir.

Yerel:
```bash
flutter pub get
flutter build apk --release
```

## Kullanım sırası

1. **Bebek odası telefonu** → "Bu telefonu KAMERA yap"
2. Çıkan **teklif QR** kodunu izleyici telefona okut
3. İzleyici telefondaki **yanıt QR** kodunu kamera telefonuna okut
4. Bağlantı kurulunca görüntü/ses gelir

Aynı Wi-Fi ağı şiddetle tavsiye edilir.

## Redmi / MIUI kritik ayarlar

Uygulama sürekli kapanıyorsa veya kamera kesiliyorsa:

1. **Ayarlar → Uygulamalar → Güvenli Bebek Kamera → Pil** → **Kısıtlama yok** / Sınırsız
2. **Otomatik başlatma** izin ver
3. **Arka plan etkinliği** aç
4. Bildirim izni açık olsun (ön plan servisi için)
5. Uygulamayı son kullanılanlardan **kilitle** (kilit ikonu)

## Önemli sınırlar

- **TURN sunucusu yok** → Farklı mobil operatörler, CGNAT, bazı modemlerde doğrudan bağlantı kurulamayabilir.
- **Uygulama kapalıyken** uzaktan kamera başlatılamaz (sunucu + FCM gerekir).
- Kamera telefonunda uygulama **açık** ve ön planda/serviste kalmalıdır.
- Bu bir prototiptir; üretim ortamı için TURN + sinyal sunucusu eklenmelidir.

## Güvenlik

Eşleştirme kodları (SDP) oturum bilgisi içerir. Sadece kendi cihazlarınız arasında paylaşın.
