# PS3 Launcher Compiler (RPCS3) — Windows GUI

<p align="center">
  <img src="./preview.jpg" alt="PS3 Launcher Compiler GUI" width="700" />
</p>

Aplikasi Windows GUI standalone untuk membuat file launcher executable (`.exe`) yang menjalankan konten **PlayStation 3** maupun menu **XMB/VSH** secara langsung melalui emulator **RPCS3** menggunakan path relatif.

> **Catatan:** Repositori ini hanya berisi utilitas pembuat launcher (compiler GUI & skrip rebuild). Tidak ada file game, ROM/ISO, `EBOOT.BIN`, firmware (`PS3UPDAT.PUP`), atau aset berhak cipta yang disertakan.

---

## Fitur Utama

- **Standalone (Tanpa File `.cs` Terpisah):** Template sumber C# untuk launcher game dan launcher XMB sudah tertanam langsung di dalam `Launcher_kompilasi.exe`. *(Jika ingin kustomisasi, letakkan `Launcher.cs` atau `Launcher_VSH-XMB.cs` di folder yang sama sebagai override opsional.)*
- **3 Mode Sumber Konten:**
  - **Folder Disc (`games\`):** Cukup masukkan nama `[FOLDER_GAME]`, otomatis membentuk `games\[FOLDER_GAME]\PS3_GAME\USRDIR\EBOOT.BIN`.
  - **Installed PKG (`dev_hdd0\game\`):** Cukup masukkan `[TITLE_ID]`, otomatis membentuk `dev_hdd0\game\[TITLE_ID]\USRDIR\EBOOT.BIN`.
  - **Path Relatif Kustom:** Input bebas atau browse langsung target executable di dalam folder RPCS3.
- **Pembacaan Metadata `PARAM.SFO` & `ICON0.PNG`:** Otomatis membaca judul dari `PARAM.SFO` (jika tersedia) dan mendukung pengambilan cepat ikon `ICON0.PNG` dari folder `PS3_GAME\` (Disc) maupun `dev_hdd0\game\[TITLE_ID]\` (PKG).
- **Opsi Peluncuran RPCS3:**
  - `Launcher XMB` (mengarah ke `dev_flash\vsh\module\vsh.self`)
  - `Fullscreen (--fullscreen)`
  - `Tanpa GUI (--no-gui)`
  - `Keluar via Stik (Select + Start)` menggunakan pemantauan XInput Player 1
- **Icon Multi-Resolusi Hybrid (Fit Tanpa Crop):** Mengonversi `.png`, `.jpg`, `.bmp`, atau `.ico` menjadi `.ico` berisi 7 ukuran (`16–48 px` format DIB/BMP 32-bit + AND mask, dan `64–256 px` format PNG) secara proporsional tanpa memotong gambar.
- **Rincian Properti Program Windows (Tab Details):** Mengisi *File Description*, *File Version*, *Product Name*, *Product Version*, *Copyright*, *Language* (LCID resmi seperti Indonesia `0x0421`, English US `0x0409`, Bahasa Netral `0x0000`, dll.), *Company*, dan *Comments*.
- **Drag & Drop & Auto-Save Preset:** Seret gambar, folder konten, atau file target langsung ke jendela GUI; pengaturan terakhir tersimpan di `%LocalAppData%\PS3LauncherCompiler\settings.ini`.

---

## Daftar File

| File | Fungsi |
| :--- | :--- |
| `Launcher_kompilasi.exe` | Aplikasi GUI utama (standalone) untuk mengompilasi launcher `.exe`. |
| `Rebuild_Launcher_kompilasi.bat` | Skrip opsional untuk mengompilasi ulang `Launcher_kompilasi.exe` dari kode sumber. |
| `icon.png` | Ikon default dari folder root yang otomatis dimuat oleh GUI. |
| `Launcher_readme.pdf` | Panduan pemakaian versi PDF. |

---

## Persyaratan Sistem

- Windows 10 / Windows 11 (64-bit atau 32-bit).
- **.NET Framework v4.0.30319** (bawaan Windows) dengan `csc.exe` di `C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe` (atau `Framework\`).
- Saat menjalankan file `.exe` hasil kompilasi, tempatkan bersama `rpcs3.exe` di folder root RPCS3:

```text
Folder_RPCS3/
├── rpcs3.exe
├── MyAppLauncher.exe                <-- Output launcher hasil kompilasi
├── MyXMBLauncher.exe                <-- (Opsional) Launcher mode XMB
├── dev_flash/vsh/module/vsh.self    <-- Diperlukan untuk mode Launcher XMB
├── dev_hdd0/game/
│   └── TITLEID01/                   <-- Contoh folder konten hasil install PKG
│       ├── ICON0.PNG
│       ├── PARAM.SFO
│       └── USRDIR/EBOOT.BIN
└── games/
    └── MyDiscFolder/                <-- Contoh folder konten format Disc
        └── PS3_GAME/
            ├── ICON0.PNG
            ├── PARAM.SFO
            └── USRDIR/EBOOT.BIN
```

---

## Cara Pakai

1. Jalankan **`Launcher_kompilasi.exe`**.
2. Pilih sumber konten (`Folder Disc`, `Installed PKG`, atau `Path Relatif Kustom`) atau centang **`Launcher XMB`** jika ingin membuat shortcut XMB.
3. Masukkan nama output `.exe` (atau klik **`= Nama Game`**).
4. Atur ikon (default `icon.png`, tombol `ICON0`, atau `Browse...`) serta isi properti program Windows.
5. Klik **`Kompilasi Launcher (.exe)`**, lalu pindahkan file `.exe` hasil kompilasi ke folder root RPCS3.

### Rebuild GUI Compiler (Opsional)

Jika Anda memodifikasi kode sumber di dalam `Rebuild_Launcher_kompilasi.bat`:
1. Tutup `Launcher_kompilasi.exe` jika sedang terbuka.
2. Jalankan `Rebuild_Launcher_kompilasi.bat` (mendukung flag CLI `--launch` dan `--no-pause`).

---

## Disclaimer

Proyek ini dibuat semata-mata sebagai alat bantu kompilasi launcher untuk emulator RPCS3. Pengguna bertanggung jawab penuh atas legalitas konten dan file cadangan pribadi yang digunakan bersama emulator.
