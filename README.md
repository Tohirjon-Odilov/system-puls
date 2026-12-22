# Puls

GNOME paneli uchun tizim monitoringi va RAM himoyachisi (GNOME 48–50, Wayland va X11).

**Panelda:** tarmoq, CPU, RAM, disk (xohlasangiz harorat va swap). RAM to'lishga yaqinlashsa sariq, to'lsa qizil bo'ladi.

**Menyuda:** CPU/RAM grafigi, swap, disk, har bir ilova qancha RAM olgani va oxirgi marta qachon ishlatilgani.

## O'rnatish

```bash
./install.sh
```

Keyin tizimdan chiqib, qayta kiring. O'chirib tashlash: `./install.sh --uninstall`.

## RAM to'lganda

| Rejim | Nima bo'ladi |
|---|---|
| O'chiq | Faqat monitoring |
| Taklif (boshlang'ich) | Nimani yopish mumkinligini va qancha joy bo'shashini aytadi, siz tasdiqlaysiz |
| Avtomatik | 30 soniya oldin ogohlantiradi, bekor qilmasangiz bitta ilovani yopadi. Yetmasa, keyingisiga o'tadi |

RAM 85% dan oshib, 10 soniya tushmasa ishga tushadi. Quyidagi ilovalarga **tegilmaydi**:

- qulflangan (menyudagi qulf belgisi). Terminal, Claude va E-IMZO boshidan qulflangan
- hozir ekranda ko'rinib turgan, jumladan ikkinchi monitorda
- ovoz chiqarayotgan yoki mikrofonni ishlatayotgan
- oxirgi 30 daqiqada ishlatilgan yoki fonda CPU sarflayotgan
- 200 MB dan kam joy olgan
- oynasi yo'q xizmatlar (Docker, tizim xizmatlari)

Ilovalar majburan o'ldirilmaydi: oddiy "Chiqish" so'raladi. Ilova saqlash haqida so'rasa, Puls to'xtaydi va xabar beradi.

**Bilib qo'ying:** ilova ichidan ochilgan jarayonlar (masalan, IDE terminalidagi dev-server) u bilan birga yopiladi. Fonda sekin yuklab olayotgan ilova ham bo'sh ko'rinishi mumkin. Bunday ilovalarni qulflab qo'ying.

## Tuzilishi

`src/core.js` sof mantiq, `apps.js` ilovalarni kuzatish, `guard.js` himoyachi, `indicator.js` panel va menyu, `prefs.js` sozlamalar.
Testlar: `gjs -m tests/core.test.js`
