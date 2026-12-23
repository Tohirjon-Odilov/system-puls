# Puls — macOS qo'llanmasi

macOS Menu Bar uchun yengil, native (`Swift + SwiftUI + Darwin C`) tizim monitoringi va RAM himoyachisi. O'zi atigi ~10–15 MB xotira oladi va Dock'da ortiqcha joy egallamaydi (`LSUIElement`).

---

## 1. Tizim talablari

- **Operatsion tizim:** macOS 14.0 (Sonoma), macOS 15 (Sequoia) yoki undan yangi
  - *Izoh:* CoreAudio orqali qaysi ilova ovoz yoki mikrofon ishlatayotganini aniqlash **macOS 14.2+** da ishlaydi. Undan eski 14.0–14.1 versiyalarda `Avtomatik` rejim ehtiyot chorasi sifatida `Taklif` rejimida ishlaydi.
- **Protsessor:** Apple Silicon (`M1`, `M2`, `M3`, `M4`) va Intel (`x86_64`)
- **Yig'ish vositasi:** Xcode yoki eng yengili — **Xcode Command Line Tools**

Command Line Tools borligini tekshirish:

```bash
swift --version
```

Agar o'rnatilmagan bo'lsa, quyidagi buyruq bilan o'rnating (to'liq Xcode yuklash shart emas):

```bash
xcode-select --install
```

---

## 2. O'rnatish va ishga tushirish

Repozitoriy ildizidan yoki `macos/` papkasi ichidan:

```bash
./install.sh
```

Bu skript quyidagi ishlarni bajaradi:
1. `swift build -c release` orqali optimallashgan binary yig'adi.
2. `macos/build/Puls.app` paketini yaratib, Apple Silicon talablariga mos `codesign --sign -` (ad-hoc) imzo qo'yadi.
3. Agar eski `Puls` ishlab turgan bo'lsa, uni to'xtatib `/Applications/Puls.app` ga (yozish huquqi bo'lmasa `~/Applications/Puls.app` ga) ko'chiradi.
4. `Puls.app` ni darhol ishga tushiradi — ekran yuqorisidagi **Menu Bar** o'ng qismida ko'rsatkichlar paydo bo'ladi.

### Yangilash

Yangi o'zgarishlarni tortib olgach, o'sha buyruqni qayta ishga tushirish kifoya:

```bash
git pull
./install.sh
```

### Faqat `.app` yig'ish (`/Applications` ga ko'chirmasdan)

```bash
./macos/build-app.sh
open macos/build/Puls.app
```

### Dasturchi rejimida ishga tushirish va testlash

```bash
cd macos
swift test          # PulsCore unit-testlarini tekshirish
swift run           # Terminaldan to'g'ridan-to'g'ri ishga tushirish
open Package.swift  # Loyihani Xcode'da ochish
```

---

## 3. Dastlabki sozlash va ruxsatlar

### Bildirishnomalar (Notifications)
1. `Puls.app` birinchi marta ishga tushganda macOS bildirishnomalarga ruxsat so'raydi — **Allow** (Ruxsat berish) ni tanlang.
2. Taklif va teskari sanoq tugmalari (*"Yopish"*, *"Bekor qilish"*, *"Hech qachon yopma"*) ekranda siz javob berguncha turishi uchun:
   - **System Settings → Notifications → Puls** bo'limiga kiring
   - Bildirishnoma uslubini `Banners` o'rniga **Alerts** qilib belgilang
   - **Time Sensitive Notifications** kalitini yoqiq qoldiring (shunda Focus / Do Not Disturb vaqtida ham 30 soniyalik yopish ogohlantirishi ko'rinadi).
3. *Qo'shimcha himoya:* Bildirishnomalar o'chirilgan bo'lsa ham, faol taklif yoki 30 soniyalik teskari sanoq Puls menyusi tepasida qizil/sariq banner sifatida jonli ko'rinib turadi.

### Tizim yonganda avtomatik ishga tushirish (Launch at Login)
1. Menu Bar'dagi Puls yozuvi ustiga bosing → **Sozlamalar…**
2. **Panel** yorlig'iga o'ting
3. **"Tizim yonganda avtomatik ishga tushirish"** kalitini yoqing (`SMAppService` orqali macOS Login Items ro'yxatiga qo'shiladi).

### Maxfiylik: qo'shimcha ruxsatlar kerak emas
Puls **Screen Recording** yoki **Accessibility** ruxsatlarini so'ramaydi:
- Oynalar ko'rinib turganini `CGWindowListCopyWindowInfo` orqali faqat oyna o'lchami va qatlamidan (oyna sarlavhasi va ekran tasvirini o'qimasdan) aniqlaydi.
- Ilovalarni yopish uchun `NSRunningApplication.terminate()` (standart `Cmd+Q` hodisasi) ishlatiladi.

---

## 4. macOS'da ko'rsatkichlar qanday o'lchanadi?

- **Umumiy RAM:** Oddiy `total - free` emas, balki macOS **Activity Monitor ("Memory Used")** bilan bir xil formula ishlatiladi:
  `Used = (internal - purgeable) + wired + compressed`.
  Fayl keshlari kerak paytda yadro tomonidan avtomatik bo'shatilgani uchun yolg'on "RAM to'ldi" ogohlantirishi chiqmaydi.
- **Xotira bosimi (Memory Pressure):** `kern.memorystatus_vm_pressure_level` kuzatiladi — yadro `WARN` yoki `CRITICAL` bosimga tushsa, foiz chegarasiga yetmasdan ham (70%+ da) himoyachi xabardor bo'ladi.
- **Ilova RAM hajmi:** Har bir jarayon uchun `proc_pid_rusage` (`ri_phys_footprint`) olinadi va barcha yordamchi/bola jarayonlari (masalan, Chrome tab'lari, Electron renderer'lar, IDE til serverlari) ota ilovaga qo'shib hisoblanadi.
- **CPU sarfi:** Apple Silicon va Intel'da farq qiluvchi `mach_timebase_info` hisobga olingan — foizlar aniq chiqadi.
- **Tarmoq:** `NET_RT_IFLIST2` (64-bit hisoblagich) orqali faqat haqiqiy `en0`, `en1`, ... Wi-Fi/Ethernet qurilmalar sanaladi (`utun*` VPN, `awdl0` AirDrop, `bridge*` kabi virtual interfeyslar trafikni ikki barobar ko'paytirib yubormaydi).
- **Disk:** APFS'ning bo'shatilishi mumkin bo'lgan kesh/snapshot hajmini (`volumeAvailableCapacityForImportantUsageKey`) hisobga oladi — Finder ko'rsatgan bo'sh joy bilan mos tushadi.
- **Harorat:** `AppleSMC` (`IOKit`) orqali o'qiladi (sukut bo'yicha o'chiq, **Sozlamalar → Panel → CPU harorati** orqali yoqiladi).
- **Portlar (`Portlar` tabi):** `lsof` chaqirmasdan, to'g'ridan-to'g'ri yadro `libproc` (`PROC_PIDFDSOCKETINFO` + `PROC_PIDVNODEPATHINFO`) orqali `< 2 ms` ichida barcha tinglanayotgan TCP portlar va ularning ishchi loyiha papkasini o'qiydi. Shuningdek Homebrew, Docker Desktop va OrbStack yo'llaridan `docker` ni o'zi topib, konteyner portlarini birlashtiradi (`×` bosilganda Docker Desktop VM emas, faqat o'sha konteyner `docker stop` bilan to'xtatiladi; macOS `ControlCenter` / AirPlay `:5000` va `:7000` tizim xizmatlari esa xavfsiz himoyalanadi).

---

## 5. O'chirib tashlash

Ilovani to'xtatib, `/Applications/Puls.app` ni o'chirish:

```bash
./install.sh --uninstall
```

Agar saqlangan sozlamalarni (`UserDefaults`) ham butunlay tozalamoqchi bo'lsangiz:

```bash
defaults delete uz.puls.macos
```

---

## 6. Ko'p uchraydigan muammolar va yechimlar

- **`swift: command not found` xatosi chiqsa:**
  Terminalda `xcode-select --install` buyrug'ini ishga tushirib, o'rnatish tugagach `./install.sh` ni qayta bajaring.
- **Menu Bar'da joy tor bo'lib Puls ko'rinmay qolsa (MacBook ekran "notch" kesigi ortida):**
  MacBook ekranlarida Menu Bar juda ko'p piktogramma bilan to'lsa, macOS chaproqdagi elementlarni kamera kesigi ortiga yashiradi. Puls **Sozlamalar → Panel** bo'limidan keraksiz yozuvlarni (masalan, Tarmoq yoki Diskni) o'chirib yozuvni ixchamlashtirishingiz mumkin.
- **CPU harorati `–` ko'rsatsa:**
  Ba'zi yangi M-seriyali protsessorlarda AppleSMC standart harorat kalitlarini yopiq tutadi; bu normal holat va boshqa ko'rsatkichlar ishlashiga ta'sir qilmaydi.
- **E-IMZO yoki muhim dastur yopilib qolmasligi uchun:**
  Standart holatda `Terminal`, `iTerm2`, `Kitty`, `Alacritty`, `Ghostty`, `WezTerm`, `Warp`, `Claude` va `E-IMZO` avtomatik himoyalangan. Istalgan boshqa ilovani menyudagi **qulf (`🔒`)** tugmasi yoki **Sozlamalar → Himoyachi → "Ilova qo'shish…"** orqali ro'yxatga qo'shishingiz mumkin.
