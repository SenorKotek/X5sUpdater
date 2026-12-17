# X5s Updater

An unofficial macOS app for installing firmware on the GameSir X5s over Bluetooth Low Energy (BLE).

> [!WARNING]
> **Use at your own risk. I tested this updater only on my own GameSir X5s ZZZ Edition.** I have not verified compatibility with other units or hardware revisions.
>
> A failed update or incompatible firmware can permanently disable your controller (brick it). I provide this software as is, without any warranty. To the fullest extent permitted by law, I accept no responsibility for any damage, malfunction, data loss, or other loss resulting from its use. You assume all risks when you choose a file and install it.

This is an independent project. It is not affiliated with or endorsed by GameSir.

## Download

[Download X5s Updater 0.1.4 for Apple Silicon](https://github.com/SenorKotek/X5sUpdater/releases/download/v0.1.4/X5sUpdater-macOS-0.1.4.zip) · macOS 13 or later

Unzip the download and open **X5sUpdater.app**. The build is locally signed and has not been notarized by Apple. You can also build it from source below.

**Bring your own firmware.** The app accepts an X5s OTA `.bin` file or a ZIP containing exactly one file named `ota.bin` at the top level. The size limit is 2 MiB. No firmware is bundled or downloaded. Features such as DualShock 4 support depend on the firmware you install.

## What it does

- Checks the firmware structure, X5s identifiers and checksums. Displays the SHA-256 hash and recognizes known builds, including stock and modified 5.01 and 5.03 images.
- Simulates the transfer locally and checks that the received bytes match the selected image. You can do this with the controller switched off.
- Finds nearby X5s controllers and checks the manufacturer, installed firmware version and Bluetooth update channels.
- Sends the selected image in blocks. Progress counts bytes acknowledged by the controller. The app waits for a repeated request before retrying an incomplete block, with up to two retries at the same offset.

A file can pass the checks and still be incompatible with your controller. The simulator cannot verify that the controller will boot or that you can downgrade or recover it.

## Install an update

1. Charge the controller and keep it close to your Mac. Close other apps that connect to it.
2. In **Firmware**, click **Choose File…** and select your BIN or ZIP. Check the file name, build and SHA-256 against the source of your firmware.
3. Click **Simulate Update** to check the transfer offline.
4. Put the X5s in Bluetooth pairing mode. On my ZZZ Edition, I used **Home + Y** (red indicator). Click **Find X5s**, allow Bluetooth access if prompted, select the device (often **GamePad05**) and click **Connect**.
5. Check the manufacturer and installed firmware version. Click **Start Update** and confirm the file to begin writing. Keep the controller powered on and the app open until the controller confirms completion.
6. After the controller restarts, reconnect and verify the firmware version and controls.

## If the transfer stops

Check the last confirmed byte count and the error in **Log**. The app stops on a timeout, disconnection or invalid acknowledgment. It cannot automatically resume an interrupted session or recover a bricked controller.

Use **Show in Finder** or **Save a Copy…** to inspect the session log. Logs are stored in `~/Library/Application Support/X5sUpdater/Logs/`. Review them before sharing because they include the device identifier, firmware details and file name.

## Build and test

On macOS with Swift 6 and Apple Command Line Tools, run the following from the repository root.

```sh
./Packaging/build.sh
```

The script compiles the app, runs the offline tests and verifies the local signature on `dist/X5sUpdater.app`. Tests use synthetic data. The project uses SwiftUI, CoreBluetooth, CryptoKit and the system zlib library.

To validate a file and simulate a transfer with 400-byte blocks from Terminal, run

```sh
.build/release/x5s-check /path/to/firmware.bin --block-size 400
```

The command-line checker runs entirely offline and never connects to a controller.
