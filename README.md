# Güvenli Bebek Kamera (ön sürüm)

Flutter tabanlı Android bebek kamerası prototipi.

## Derleme
GitHub Actions, `main` veya `master` dalına push yapıldığında Android release APK üretir.
Derleme tamamlanınca Actions çalışmasının **Artifacts** bölümünden APK indirilebilir.

## Önemli bağlantı sınırları
Bu ön sürümde eşleştirme teklif/yanıtı QR kodla elle aktarılır ve STUN kullanılır.
TURN sunucusu veya bulut sinyalleşmesi olmadığı için farklı mobil operatör ağları,
CGNAT ve bazı modemlerde doğrudan bağlantı başarısız olabilir. İnternet üzerinden
her ağda garantili bağlantı sunmaz.

Kamera telefonu uygulama açıkken ve kamera izni verilmişken görüntü/ses yayınlar.
Uygulama kapalıyken uzaktan kamerayı gizlice başlatma özelliği yoktur.
