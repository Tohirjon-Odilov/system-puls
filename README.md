# Puls

**Linux (GNOME 48–50, Wayland va X11)** hamda **macOS (macOS 14 Sonoma+, Apple Silicon va Intel)** uchun yengil tizim monitoringi va aqlli RAM himoyachisi.

---

## Imkoniyatlar

- **Yuqori panelda (GNOME Panel / macOS Menu Bar):**
  - Tarmoq tezligi (`↑` yuklash, `↓` yuklab olish — VPN/Docker virtual interfeyslarini ikki marta sanamaydi)
  - CPU yuklamasi (`%`) va ixtiyoriy CPU harorati (`°C`)
  - RAM sarfi (`ishlatilgan/jami GB`) va ixtiyoriy Swap
  - Disk bandligi (`ishlatilgan/jami GB`) va to'lish ogohlantirishi
  - Ko'rsatkichlar xavfli chegaraga yaqinlashganda **to'q sariq**, to'lganda **qizil** rangga kiradi
- **Ochiladigan menyuda (`Ilovalar` va `Portlar` tablari):**
  - Oxirgi 60 ta o'lchov bo'yicha jonli **CPU va RAM grafiklari**, Swap hamda Disk chiziqlari
  - **Ilovalar bo'limida:** eng ko'p RAM olayotgan ochiq ilovalar (bola jarayonlari bilan birga), oxirgi ishlatilgan vaqti, bir bosishda oldinga chiqarish, **qulflash (`🔒`)** yoki **xavfsiz yopish (`×`)**, barcha bo'sh ilovalarni bir yo'la yopish va himoyachi rejimini (`O'chiq` / `Taklif` / `Avtomatik`) almashtirish
  - **Portlar bo'limida:** lokal dev-serverlar (`:3000`, `:4200`, `:5173`, `:8080` va h.k. — loyiha papkasi nomi bilan, masalan `node · hrm-mono`) hamda **Docker konteyner portlari** (`sozly-grafana`, `postgres` va h.k.), tezkor qidiruv, `Barchasi` filtri va bir bosishda portni bo'shatish (`×` — jarayonni to'xtatish yoki `docker stop`)

---

## O'rnatish qo'llanmasi

Avval repozitoriyni yuklab oling:

```bash
git clone git@github.com:Tohirjon-Odilov/system-puls.git
cd system-puls
```

*(SSH sozlanmagan bo'lsa: `git clone https://github.com/Tohirjon-Odilov/system-puls.git`)*

Ikkala operatsion tizimda ham bitta buyruq ishlaydi (`install.sh` tizimni o'zi aniqlaydi):

```bash
./install.sh
```

### 1. Linux (GNOME 48–50)

**Talablar:**
- GNOME Shell 48, 49 yoki 50
- `glib-compile-schemas` (Ubuntu/Debian'da: `sudo apt install libglib2.0-bin`)
- `pw-dump` (PipeWire — ovoz va mikrofon ishlatayotgan ilovalarni aniqlash uchun; zamonaviy Ubuntu/Fedora'da standart bor)

**Qadamlar:**
1. `./install.sh` buyrug'ini ishga tushiring.
2. Ochiq ishlaringizni saqlab, **tizimdan chiqing (Log Out) va qayta kiring** (Wayland'da GNOME yangi kengaytmani faqat qayta kirganda yuklaydi).
3. Yuqori panelning o'ng tomonida **Puls** ko'rsatkichlari paydo bo'ladi.

**Foydali buyruqlar (Linux):**
```bash
gnome-extensions prefs puls@local     # Sozlamalar oynasini ochish
gnome-extensions disable puls@local   # Vaqtincha o'chirib turish
gnome-extensions enable puls@local    # Qayta yoqish
./install.sh --uninstall              # Butunlay o'chirib tashlash
```

### 2. macOS (macOS 14 Sonoma va undan yangi)

Batafsil macOS qo'llanmasi: **[`macos/README.md`](macos/README.md)**.

**Talablar:**
- macOS 14.0 yoki undan yangi (Apple Silicon M1/M2/M3/M4 va Intel)
- Xcode yoki faqatgina Command Line Tools (`xcode-select --install`)

**Qadamlar:**
1. Agar Command Line Tools o'rnatilmagan bo'lsa, terminalda `xcode-select --install` ni bajaring.
2. `./install.sh` buyrug'ini ishga tushiring — u `Puls.app` ni `release` rejimda yig'adi, `/Applications/Puls.app` ga joylaydi va darhol ishga tushiradi (tizimdan chiqib-kirish shart emas).
3. Bildirishnomalar so'ralganda **Allow** tugmasini bosing.
4. Kompyuter yonganda avtomatik ishga tushishi uchun: Puls menyusi → **Sozlamalar… → Panel → "Tizim yonganda avtomatik ishga tushirish"** ni yoqing.

**O'chirib tashlash (macOS):**
```bash
./install.sh --uninstall
```

---

## RAM himoyachisi qanday ishlaydi?

RAM **85%** dan oshib (yoki yadro xotira bosimi — Linux PSI / macOS Memory Pressure ko'tarilib), **10 soniya** davomida tushmasa himoyachi ishga tushadi. Qisqa bir lahzalik sakrashlarga chalg'imaydi.

| Rejim | Nima bo'ladi |
|---|---|
| **O'chiq** | Faqat monitoring qiladi, RAM to'lsa ham hech narsa qilmaydi |
| **Taklif** *(standart)* | Qaysi bo'sh yotgan ilovalarni yopish mumkinligini va qancha RAM bo'shashini bildirishnomada ko'rsatadi — siz tasdiqlaysiz |
| **Avtomatik** | Yopishdan **30 soniya oldin** ogohlantiradi va teskari sanoq boshlaydi. Bekor qilmasangiz eng ko'p joy olgan bitta bo'sh ilovani yopadi; RAM hali ham bo'shamasa 1 daqiqadan keyin navbatdagisiga o'tadi |

### Qaysi ilovalarga hech qachon tegilmaydi?

Quyidagilardan birortasi bajarilsa, Puls u ilovani **yopmaydi**:

1. **Qulflangan (himoyalangan) ilovalar:** menyuda yonidagi qulf (`🔒`) belgisi bosilganlar. Standart holatda terminallar (*GNOME Terminal, Ptyxis, Console, macOS Terminal, iTerm2, Kitty, Alacritty, Ghostty, WezTerm, Warp*), **Claude** va **E-IMZO** oldindan himoyalangan.
2. **Hozir ekranda ko'rinib turgan ilovalar:** fokusdagi yoki istalgan monitorda ko'rinib turgan (oldingi katta oyna to'liq to'sib qo'ymagan) ilovalar.
3. **Ovoz yoki mikrofon ishlatayotgan ilovalar:** musiqa, video, Zoom/Meet/Telegram qo'ng'irog'i ketayotgan ilovalar (ovoz holatini aniqlab bo'lmaydigan muhitda `Avtomatik` rejim xavfsizlik uchun o'z-o'zidan `Taklif` rejimiga tushadi).
4. **Yaqinda ishlatilgan ilovalar:** oxirgi **30 daqiqa** ichida ochilgan yoki ko'rilgan ilovalar.
5. **Fonda ish bajarayotgan ilovalar:** bitta yadroga nisbatan **5%** va undan ko'p CPU sarflayotgan ilovalar (kompilyatsiya, render, indeksatsiya va h.k.).
6. **Kichik ilovalar:** **200 MB** dan kam RAM olgan ilovalar.
7. **Oynasi yo'q tizim xizmatlari:** Docker, ma'lumotlar bazasi, fon daemon'lari.

### Xavfsiz yopish qoidasi

- Puls **hech qachon** `SIGKILL` (`kill -9` / `forceTerminate`) ishlatmaydi — faqat odatiy **"Chiqish"** (`Quit` / `Cmd+Q`) so'rovini yuboradi.
- Agar ilovada saqlanmagan hujjat bo'lib, u *"Saqlansinmi?"* oynasini chiqarsa, Puls kutadi, jarayonni majburan uzmaydi, ilovani 1 soatga tinch qo'yadi va sizga oynani tekshirish haqida xabar beradi.
- Agar ilova oynasini yopib, menyu satrida / tray'da fonda qolib ketsa (masalan, Telegram) va sozlamalarda *"Fonda qolganini ham to'xtatish"* yoqiq bo'lsa, odatiy `SIGTERM` orqali to'xtash so'raladi.

> **Muhim eslatma:** Ilova ichidan ochilgan bola jarayonlar (masalan, VS Code / WebStorm ichki terminalida ishga tushirilgan `npm run dev` serveri) o'sha ilova bilan bitta guruh hisoblanadi va ilova yopilsa birga yopiladi. Shuningdek, fonda juda kam CPU sarflab sekin fayl yuklab olayotgan ilova bo'sh ko'rinishi mumkin — bunday ilovalarni menyudagi **qulf belgisi** bilan himoyalab qo'ying.

---

## Sozlamalar ro'yxati

Sozlamalarni menyuning pastki qismidagi **Sozlamalar** tugmasi orqali o'zgartirish mumkin:

| Sozlama | Standart | Izoh |
|---|---|---|
| Nima qilinsin (`mode`) | `Taklif` | `O'chiq`, `Taklif` yoki `Avtomatik` |
| RAM to'ldi chegarasi | `85%` | `50%` – `98%` oralig'ida |
| Kutish vaqti (Avtomatik) | `30 soniya` | Avtomatik yopishdan oldin bekor qilish uchun beriladigan vaqt |
| Takliflar orasidagi tanaffus | `10 daqiqa` | Qayta-qayta bezovta qilmaslik uchun tanaffus (`Keyinroq` bosilsa 3 barobar) |
| Bo'sh turish muddati | `30 daqiqa` | Necha daqiqa ishlatilmagan ilova bo'sh hisoblanishi |
| CPU chegarasi | `5%` | Shundan ko'p CPU sarflasa ilova band deb hisoblanadi |
| Eng kam RAM hajmi | `200 MB` | Shundan kam joy olgan mayda ilovalarga tegilmaydi |
| Fonda qolganini to'xtatish | `Yoqiq` | Oynasi yopilgach tray/menyu satrida qolgan ilovalarni ham to'xtatish |
| Yangilanish oralig'i | `2 soniya` | Panel va grafiklar yangilanish tezligi (`1` – `10` soniya) |
| Disk ogohlantirishi | `90%` | Kuzatilayotgan disk (standart `/`) to'lganda xabar berish |
| Panel ko'rsatkichlari | Tarmoq, CPU, RAM, Disk | Harorat va Swap'ni ham panelga qo'shish yoki istalganini yashirish mumkin |

---

## Portlarni boshqarish (`Portlar` tabi)

Menyudagi **`Portlar`** bo'limi dasturchilar uchun band qolib ketgan portlarni tez topish va bo'shatishga mo'ljallangan:

- **Lokal dev-serverlar:** `node`, `python`, `java`, `go`, `bun`, `php` va boshqa jarayonlar qaysi loyiha papkasidan ishga tushirilgani bilan birga chiqadi (masalan, `:4200  node · hrm-mono`). `×` bosilganda avval odatiy `SIGTERM` yuboriladi; jarayon qotib qolgan bo'lsa 2 soniyadan keyin port majburan bo'shatiladi (ota Terminal yoki IDE yopilmaydi).
- **Docker konteynerlari:** Konteyner tashqariga chiqargan portlar (`0.0.0.0:3000->3000/tcp`, `127.0.0.1:8090->8080/tcp`) avtomatik aniqlanadi. `×` bosilganda Docker daemon emas, faqat o'sha konteyner (`docker stop`) to'xtatiladi.
- **Toza ro'yxat + qidiruv:** Sukut bo'yicha faqat asosiy dev va Docker portlari (`< 32768`) ko'rsatiladi — IDE va tizimning vaqtinchalik ichki portlari ro'yxatni to'ldirib yubormaydi. Qidiruv maydoniga port raqami yoki nom yozilsa (masalan `64443` yoki `postgres`), yashirin portlar orasidan ham topadi; **`Barchasi`** tugmasi esa hamma tinglanayotgan portlarni ko'rsatadi.
- **Xavfsizlik:** Tizim xizmatlari (`root`, `ControlCenter`, `gnome-shell`) va himoyalangan GUI ilovalar (`E-IMZO` kabi) tasodifan o'chirib yuborilmasligi uchun ularning `×` tugmasi bloklanadi.
- **0% fon yuklamasi:** Portlar faqat menyu ochilgandagina tekshiriladi.

---

## Loyiha tuzilishi va testlar

```text
system-puls/
├── install.sh                 # Universal o'rnatish skripti (Linux va macOS)
├── src/                       # Linux (GNOME Shell 48–50 kengaytmasi, GJS)
│   ├── core.js                # Sof mantiq va parserlar (RAM, jarayon, port)
│   ├── metrics.js             # /proc va /sys o'lchovlari
│   ├── apps.js                # Ochiq ilovalar, PipeWire ovoz va oyna ko'rinishi
│   ├── ports.js               # Tinglanayotgan TCP portlar va Docker konteynerlar
│   ├── guard.js               # RAM himoyachisi va bildirishnomalar
│   ├── indicator.js           # Panel ko'rsatkichi, Ilovalar va Portlar menyusi
│   ├── prefs.js               # Libadwaita sozlamalar oynasi
│   └── schemas/               # GSettings sxemasi
├── tests/
│   └── core.test.js           # Linux sof mantiq testlari
└── macos/                     # macOS (Swift + SwiftUI + Darwin C ko'prigi)
    ├── Package.swift          # Swift Package Manager konfiguratsiyasi
    ├── build-app.sh           # Puls.app yig'ish va codesign skripti
    ├── install.sh             # /Applications ga o'rnatish skripti
    ├── Info.plist             # macOS Menu Bar app metama'lumotlari
    ├── README.md              # macOS uchun batafsil qo'llanma
    ├── Sources/
    │   ├── PulsCore/          # Sof mantiq (Core.swift)
    │   ├── CPulsDarwin/       # Mach, sysctl, libproc soketlar, AppleSMC, CoreAudio (C)
    │   └── Puls/              # AppKit/SwiftUI Menu Bar ilovasi (Ilovalar + Portlar)
    └── Tests/
        └── PulsCoreTests/     # XCTest unit-testlari
```

**Testlarni ishga tushirish:**

- **Linux:**
  ```bash
  gjs -m tests/core.test.js
  ```
- **macOS:**
  ```bash
  cd macos && swift test
  ```
