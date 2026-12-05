# SadeWin

[English](README.md) · **Türkçe**

**Windows'u sadeleştiren, hızlandıran ve onaran tek dosyalık araç.** Türkçe ve İngilizce arayüz; Windows'un diline göre kendiliğinden seçilir, sol alttaki **TR · EN** ile değiştirilebilir.

Kurulum yok, reklam yok, kayıt yok. Tek bir PowerShell dosyası; açılınca sade bir pencere gelir, istediğin maddeleri seçip **Uygula**'ya basarsın.

## İndir

**[Son sürümü indir → SadeWin.exe](https://github.com/evertyege/SadeWin/releases/latest/download/SadeWin.exe)**

Çift tıkla, yönetici iznine **Evet** de. Kurulum gerekmez.

> Exe imzalı olmadığı için Windows "Bilinmeyen yayımcı" uyarısı verebilir: **Ek bilgi → Yine de çalıştır**. Bazı antivirüsler PowerShell'den derlenmiş exe'leri yanlışlıkla şüpheli bulabilir; içi açık kaynaktır ve exe her sürümde GitHub'ın kendi sunucusunda bu repodaki `sadewin.ps1`'den otomatik derlenir. İstersen aşağıdaki PowerShell yolunu kullan.

## PowerShell ile çalıştırma

**Başlat**'a sağ tıkla → **Terminal (Yönetici)** veya **Windows PowerShell (Yönetici)** aç ve şunu yapıştır:

```powershell
irm https://raw.githubusercontent.com/evertyege/SadeWin/main/sadewin.ps1 | iex
```

Ya da `sadewin.ps1` dosyasını indir, sağ tıkla → **PowerShell ile çalıştır**. Yönetici izni yoksa araç kendisi ister.

## Neler yapıyor?

| Bölüm | İçerik |
|---|---|
| **Hızlandır** | Gereksiz hazır uygulamaları kaldırma, açılış programları, arka plan uygulamaları, animasyonlar, güç planı |
| **Temizle** | Geçici dosyalar, geri dönüşüm kutusu, Windows Update artıkları, WinSxS küçültme, hazırda bekletme, disk kullanım raporu |
| **Sadeleştir** | Başlat menüsü reklamları, Copilot, aramadaki Bing, haber paneli, telemetri, Edge ısrarları, OneDrive |
| **Kullanım** | Dosya uzantıları, gizli dosyalar, eski sağ tık menüsü, Alt+Shift dil değişimi, yapışkan tuşlar, görev çubuğu hizası |
| **Güncelleme** | Otomatik yeniden başlatmayı engelleme, 5 hafta duraklatma, sürücü güncellemelerini kapatma, tüm programları güncelleme (winget), takılan güncellemeyi sıfırlama |
| **Onar** | DISM + SFC, yazıcı kuyruğu, internet sıfırlama, Wi-Fi kopması, ses/Bluetooth, kendiliğinden uyanma, arama onarımı, virüs taraması, mavi ekran geçmişi |
| **Bilgi** | Sistem özeti, Windows 11 uyumluluğu, lisans durumu, BitLocker kurtarma anahtarı, pil sağlığı raporu |

## Güvenlik

- Uygulamadan önce varsayılan olarak **sistem geri yükleme noktası** oluşturulur.
- **↺ geri alınabilir** etiketli maddeler tek tıkla eski haline döner (seç → **Geri al**).
- Geri alınamayan maddeler (**⚠ kalıcı**) uygulanmadan önce onay ister.
- Çalışan bir işlem **Durdur** ile her an kesilebilir.
- BitLocker kurtarma anahtarı yalnızca ekranda gösterilir, günlük dosyasına yazılmaz.
- Her işlem `%TEMP%\SadeWin.log` dosyasına kaydedilir.
- Kod açık; çalıştırmadan önce okuyabilirsin. İnternetten veri göndermez, dışarıdan bir şey indirmez (winget güncellemesi hariç).

## Gereksinimler

Windows 10 veya 11, yönetici yetkisi. Windows PowerShell 5.1 (Windows'ta zaten yüklü).

## Lisans

MIT
