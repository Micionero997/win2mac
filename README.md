# win2mac — Windows 11 USB Creator for macOS

A native macOS SwiftUI application that automates creating a bootable Windows 11 USB flash drive on a Mac using the FAT32/MBR + `wimlib` `install.wim` splitting workflow.

> [!IMPORTANT]
> **Disclaimer & Licensing Notice**
>
> - **Not Affiliated with Microsoft:** `win2mac` is an independent, unofficial open-source utility. It is **not** affiliated with, endorsed by, sponsored by, or associated with Microsoft Corporation.
> - **No Windows License or Product Key Included:** This application **does not contain, bundle, distribute, generate, sell, or bypass** any Microsoft Windows license, product key, activation tool, or Windows operating system files/ISOs. You are solely responsible for obtaining a valid Windows 11 license from Microsoft or an authorized retailer to activate and use Windows 11.
> - **Official Microsoft Download Only:** The integrated "Download Windows 11 ISO" button simply loads Microsoft's official public download page (`https://www.microsoft.com/en-us/software-download/windows11`) in an embedded `WKWebView`. Any ISO file you download is fetched directly from Microsoft's servers and is subject to the [Microsoft Software License Terms](https://www.microsoft.com/en-us/Useterms/Retail/Windows/11/UseTerms_Retail_Windows_11_English.htm).
> - **Trademarks:** Microsoft, Windows, and Windows 11 are registered trademarks of Microsoft Corporation. macOS, Mac, and Finder are trademarks of Apple Inc.
> - **Data Loss Warning:** Creating a bootable USB drive **permanently erases all data** on the selected external USB drive. Although this app restricts selection to external physical drives only, always verify the target drive before proceeding. This software is provided "AS IS", without warranty of any kind.
> - **Compatibility Note:** The resulting USB drive is intended to boot and install Windows 11 on compatible x64 PCs. Apple Silicon Macs cannot natively boot standard x64 Windows installation media.

## Features

- **Integrated Official Windows 11 ISO Downloader:** Opens Microsoft's official download page inside the app, intercepts the `.iso` download with native progress and speed tracking, and automatically selects the downloaded file when complete.
- **Select Existing `.iso`:** Choose a local `.iso` file via the file picker or drag and drop it onto the ISO section.
- **Safe External-Only USB Picker:** Lists only external physical USB drives (never your internal macOS boot disk), auto-refreshes when drives are connected/removed, and asks for explicit confirmation before erasing.
- **One-Click `wimlib` Installer:** Automatically detects `wimlib-imagex` and offers a one-click Homebrew install button if missing.
- **Automated 5-Step Pipeline:**
  1. Formats the USB drive as `MS-DOS (FAT32)` with `Master Boot Record (MBR)` (`diskutil eraseDisk MS-DOS WIN11 MBR`).
  2. Mounts the Windows 11 `.iso` (`hdiutil attach`).
  3. Copies all installation files (excluding `sources/install.wim` when it exceeds the 4 GB FAT32 limit) with live byte-level progress and cancellation support.
  4. Splits `sources/install.wim` into `< 4 GB` `.swm` parts onto the USB drive using `wimlib-imagex split ... 4000`.
  5. Unmounts the ISO and safely ejects the USB drive.

## Requirements

- macOS 14.0 (Sonoma) or later
- An 8 GB or larger USB flash drive
- [Homebrew](https://brew.sh) + `wimlib` (`brew install wimlib`, or install directly from inside the app)

## Build & Install

```bash
chmod +x build_app.sh
./build_app.sh

# Launch the app
open build/Win11USBCreator.app

# Optional: install to /Applications
cp -R build/Win11USBCreator.app /Applications/
```

## License

The source code of `win2mac` is released under the [MIT License](LICENSE). This license applies **only** to this macOS utility's source code and does **not** grant any rights or licenses to Microsoft Windows or any third-party software (`wimlib`, Homebrew, etc.).
