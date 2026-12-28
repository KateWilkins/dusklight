# Installing Dusklight on Apple Vision Pro

This fork of [Dusklight](https://github.com/TwilitRealm/dusklight) adds **DusklightVision**, a native Apple Vision Pro app. It runs the Dusklight engine, a reverse-engineered reimplementation of Twilight Princess, in a visionOS window that can be shown in 2D, in per-eye 3D, or as a head-tracked 3D Portal. You build the engine libraries with CMake, then build, sign and install the app from Xcode. You supply your own copy of the game.

## Requirements

- An Apple silicon Mac with Xcode and the visionOS platform installed (Xcode > Settings > Components). The app's deployment target is visionOS 26.0.
- [CMake](https://cmake.org) 3.25 or later and [Ninja](https://ninja-build.org), for example `brew install cmake ninja`.
- [Rust](https://rustup.rs) installed with `rustup`, plus the visionOS targets (see Build). The engine builds the Rust `nod` library for reading disc images.
- Python 3, which Dusklight's build uses.
- Git, to clone the repository and its submodules.
- An Apple developer account added to Xcode, for signing the app.
- An Apple Vision Pro with Developer Mode turned on, paired with Xcode.
- A Bluetooth game controller paired with the headset.
- Your own Twilight Princess disc image (see Game files).

## Game files

Dusklight does not provide any copyrighted assets, and this repository contains none. Dump your own GameCube or Wii copy of Twilight Princess; the [Dolphin wiki](https://wiki.dolphin-emu.org/index.php?title=Ripping_Games) explains how. The app imports `.iso`, `.rvz` and `.gcm` images. You import the image inside the app after installing it (see First launch and importing your disc), so keep it somewhere the headset's Files picker can reach, such as iCloud Drive.

## Build

Run these in Terminal.

1. Clone this fork with its submodules:

   ```sh
   git clone --recursive https://github.com/KateWilkins/dusklight.git dusklight-avp
   cd dusklight-avp
   git submodule update --init --recursive
   ```

2. Add the Rust targets for visionOS, once:

   ```sh
   rustup target add aarch64-apple-visionos aarch64-apple-visionos-sim
   ```

3. Build the engine library for the headset. This configures `build/visionos-device` with the `visionos-device` preset (Release, Ninja) and builds `dusklight_vision_lib`:

   ```sh
   cmake --preset visionos-device
   cmake --build build/visionos-device --target dusklight_vision_lib
   ```

4. Build the engine library for the simulator, in `build/visionos-simulator`:

   ```sh
   cmake --preset visionos-simulator
   cmake --build build/visionos-simulator --target dusklight_vision_lib
   ```

   The Xcode project chooses the matching build directory itself: [`platforms/visionos/Config/DusklightEngine.xcconfig`](platforms/visionos/Config/DusklightEngine.xcconfig) points headset builds at `build/visionos-device` and simulator builds at `build/visionos-simulator`. Build both if you want to run the app and its tests in the simulator as well as on the headset. After changing engine code, rebuild the library for the platform you are using before building in Xcode.

## Install on Apple Vision Pro

1. Open [`platforms/visionos/DusklightVision.xcodeproj`](platforms/visionos/DusklightVision.xcodeproj) in Xcode.
2. Set your signing team and, if you want, your own bundle identifier. By default the app is signed with no team selected and uses the bundle identifier `dev.twilitrealm.dusk.vision` (the test bundles use `dev.twilitrealm.dusk.vision.tests` and `dev.twilitrealm.dusk.vision.uitests`). To use your own without changing any tracked file, copy the template to a local file, which git ignores:

   ```sh
   cp platforms/visionos/Config/Local.xcconfig.example platforms/visionos/Config/Local.xcconfig
   ```

   Then edit `platforms/visionos/Config/Local.xcconfig` and set `DEVELOPMENT_TEAM` to your Apple Developer Team ID (shown in Xcode > Settings > Accounts when you select your team) and `DUSKLIGHT_BUNDLE_ID` to a bundle identifier of your own, for example:

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   DUSKLIGHT_BUNDLE_ID = com.example.dusklight.vision
   ```

   Because `Local.xcconfig` is gitignored, your personal signing details stay out of the repository. You can also choose your team in Xcode instead: select the **DusklightVision** target, open **Signing & Capabilities**, and pick your team (signing is automatic). If Xcode says the bundle identifier is unavailable, set a different `DUSKLIGHT_BUNDLE_ID` in `Local.xcconfig`. Changing the bundle identifier installs the app as a separate app, with its own container, disc image, mods and saves.
3. On the headset, turn on Developer Mode in **Settings > Privacy & Security** if it is not already on, and pair the headset with Xcode.
4. Choose the **DusklightVision** scheme and your Vision Pro as the run destination, then press **Run**. Xcode builds, signs and installs the app. For a Release build, set the scheme's Run action to Release (Product > Scheme > Edit Scheme).

## First launch and importing your disc

1. Launch **DusklightVision** on the headset. With no disc image imported, the **Game Disc** panel asks you to import one.
2. Tap **Import .iso or .rvz Disc Image…** and choose your disc image in Files.
3. The app copies the image into its Documents folder, so it is found again on later launches, and starts the game once the copy has succeeded. You can change the disc later from **Settings > Game & Mods > Game Disc**.

## Mods and texture packs

Open **Mods** in the ornament on the left of the game window, or **Settings > Game & Mods > Mods & Textures**, then tap **Import** and choose one of these in Files:

- A folder of Dolphin-style replacement textures (`tex1_*.dds` or `tex1_*.png`), such as a 4K texture pack. It is copied into `Documents/texture_replacements/` under its folder name.
- A `.dusk` mod archive with `mod.json` at its root, or a mod folder containing `mod.json`. It is copied into `Documents/mods/`.

The **Mods & Textures** panel lists texture packs and mods separately, and shows anything in `Documents/mods` that Dusklight will not load. Each item has an **Enabled** switch and a delete button. Disabling a texture pack moves it to `Documents/texture_replacements_disabled/`; disabling a mod records it in the game's configuration. Texture pack changes reload straight away while the game is running. Newly imported mods are picked up when the app starts, so they load on the next launch.

## Cloud Saves

In **Settings**, under **Cloud Saves**:

1. Turn on **Enable Cloud Saves**.
2. Tap **Cloud Folder** and choose a folder in iCloud Drive.
3. Use **Sync Now** to sync immediately.

Cloud Saves sync GameCube memory card saves (`.gci` files and `MemoryCard*.raw` images). The newer save replaces the older one. Syncing also runs at launch, when the app moves to the foreground or background, when a save changes, and when you quit. Disc images, mods and texture packs are never synced.

## Controls

- Pair your game controller with the headset before playing. The ornament on the left of the game window holds **Play/Pause**, **3D Enable**, **Mods**, **Screenshot** and **Settings**.
- **Settings** has **Dimming**, **Render Mode** (2D, 3D Window or 3D Portal), **Stereo Strength** in 3D Window, the portal controls in 3D Portal (**Portal World Scale**, **Portal Size**, **Portal Height**, **Portal Distance** and **Recenter Portal in Front of Me**), **Curved screen** and **Curvature**, Cloud Saves, **Face Button Layout**, **Show Frame Rate**, **Game Disc**, **Mods & Textures** and **Quit Game**.
- **Face Button Layout** defaults to Automatic, which uses the printed letters on Nintendo controllers. Positional maps the bottom button to A and the right button to B, like an Xbox controller.
- In 3D Portal, **Exit 3D Portal** returns to the game window.
- **Screenshot** saves a Spatial Photo to Photos while a 3D mode is on, and a normal screenshot in 2D. The app asks for permission to add to Photos the first time.
- Settings are saved between launches. While the game is paused, status pills show the render mode, the curved-screen setting, a Paused pill and the disc image name.

## Tests

Build the simulator engine library first (step 4 of Build). Then run both test suites on a visionOS simulator:

```sh
xcodebuild test -project platforms/visionos/DusklightVision.xcodeproj -scheme DusklightVision -destination 'platform=visionOS Simulator,name=Apple Vision Pro' -only-testing:DusklightVisionTests
xcodebuild test -project platforms/visionos/DusklightVision.xcodeproj -scheme DusklightVision -destination 'platform=visionOS Simulator,name=Apple Vision Pro' -only-testing:DusklightVisionUITests
```

If you have more than one Apple Vision Pro simulator, replace `name=Apple Vision Pro` with `id=` followed by the simulator's identifier from `xcrun simctl list devices`. `DusklightVisionTests` contains the unit tests, including C++ and Metal stereo checks, and `DusklightVisionUITests` drives the app's panels and import pickers.
