<div align="center">
  <img src="res/logo.png" alt="Logo" width="640">

  <p align="center">
    <a href="https://twilitrealm.dev">Official Website</a>
    •
    <a href="https://discord.gg/6NpMhefCK9">Discord</a>
    •
    <a href="https://github.com/edgytoast/avp-ports-index/blob/main/ports/dusklight.md"><img src="https://img.shields.io/badge/AVP_Ports_Index-listed-0A84FF" alt="Listed in the AVP Ports Index" align="absmiddle"></a>
  </p>
</div>

# Apple Vision Pro fork

This repository is a fork of [Dusklight](https://github.com/TwilitRealm/dusklight) that adds an Apple Vision Pro (visionOS) app. Dusklight is the work of the TwilitRealm team and its contributors, and this fork builds on their reverse-engineered reimplementation of Twilight Princess. All credit for Dusklight itself belongs to them; the original overview, setup instructions and credits are kept below.

The fork adds **DusklightVision**, a native visionOS app written in SwiftUI and RealityKit, in [`platforms/visionos/`](platforms/visionos/). It runs the Dusklight engine and shows the game in a visionOS window or in a head-tracked 3D Portal. As with Dusklight on other platforms, you supply your own copy of the game: no Nintendo assets are included.

What this fork changes and adds for Apple Vision Pro:

- **Engine on visionOS.** CMake presets `visionos-device` and `visionos-simulator` build the engine as a static library, `dusklight_vision_lib`, which the Xcode app links. CMake applies three local patches automatically: [`platforms/visionos/patches/aurora-visionos.patch`](platforms/visionos/patches/aurora-visionos.patch) (offscreen Metal rendering of each eye into IOSurfaces, pause, and controller face-button layout), [`platforms/visionos/patches/borealis-visionos.patch`](platforms/visionos/patches/borealis-visionos.patch) (visionOS platform detection and file handling) and [`platforms/visionos/patches/dawn-metal-bc-visionos.patch`](platforms/visionos/patches/dawn-metal-bc-visionos.patch) (lets Dawn's Metal backend use BC1–BC7 compressed textures on visionOS, which texture packs need).
- **Per-eye stereo rendering.** The engine renders separate left- and right-eye views (`src/dusk/vision_stereo.cpp` and stereo fixes across the JSystem and game rendering code), triple-buffered and paced to the game's frame rate. The 3D scene stays behind the window or portal glass in both 3D modes.
- **Three render modes.** **2D**, **3D Window** (per-eye stereo in the game window, using the headset's own IPD, with a **Stereo Strength** slider) and **3D Portal** (a head-tracked stereo window in a mixed immersive space, with **Portal World Scale**, **Portal Size**, **Portal Height**, **Portal Distance** and **Recenter Portal in Front of Me**).
- **visionOS window and controls.** A leading ornament with Play/Pause, 3D Enable, Mods, Screenshot and Settings, in the style of the NxNative Vision Pro app; a **Curved screen** with adjustable curvature; room **Dimming** (Off, Semi-Dark, Dark); an optional frame-rate badge; and settings that are saved between launches.
- **Spatial Photo screenshots.** The Screenshot button saves a Spatial Photo to Photos while a 3D mode is on, and a normal screenshot in 2D.
- **Cloud Saves.** Sync GameCube memory card saves with a folder you choose in iCloud Drive.
- **Controllers.** Gamepad presses go to the game rather than the visionOS interface, short taps are latched so they are not missed, and **Face Button Layout** (Automatic, Nintendo Labels, Positional) controls how face buttons map.
- **Tests.** Unit tests in `DusklightVisionTests` and UI tests in `DusklightVisionUITests`.

To build and install the Vision Pro app, see [Installing Dusklight on Apple Vision Pro](AVP-INSTALL.md).

# Overview

Dusklight is a reverse-engineered reimplementation of Twilight Princess.

It aims to be as accurate as possible to the original while also providing new options, enhancements, and tools to customize your experience.

> [!IMPORTANT]
> Dusklight's official website is https://twilitrealm.dev/, any other website is not affiliated and may be promoting AI-generated misinformation.

# Setup

> [!IMPORTANT]
> Dusklight does *not* provide any copyrighted assets. You must provide your own copy of the original game.

> [!IMPORTANT]
> At a minimum, Dusklight requires a GPU with support for D3D12, Vulkan 1.1+, or Metal. For older devices, best-effort support is provided for D3D11 and OpenGL ES (Android), but will not achieve full accuracy or performance. Your experience with specific hardware, operating systems, and drivers may vary.

### 1. Dump your game

You must dump your own copy of the game. Please see [this article](https://wiki.dolphin-emu.org/index.php?title=Ripping_Games) for instructions. After dumping, you can use a program like [Dolphin](https://dolphin-emu.org/) or [nodtool](https://github.com/encounter/nod/releases) to convert the `.iso` to `.rvz` to save space.

Dusklight currently supports all commercial discs except for Wii's Korean release.

> [!NOTE]
> Dusklight is based on the [Twilight Princess decompilation](https://github.com/zeldaret/tp), which is currently only matching for GameCube. As a result, even when playing Dusklight with a Wii disc, you will be presented with the GameCube version's HUD and certain other specificities.

### 2. Install Dusklight

Visit the [official installation guide](https://twilitrealm.dev/install/) for full instructions.

# Building

To build and install Dusklight for Apple Vision Pro, follow [Installing Dusklight on Apple Vision Pro](AVP-INSTALL.md).

Please also see the [code conventions](docs/code-conventions.md).

# Credits

Special thanks to the [TP decompilation](https://github.com/zeldaret/tp) team, the GC/Wii decompilation community, the [Aurora](https://github.com/encounter/aurora) developers, the [TP speedrunning community](https://zsrtp.link), and all [contributors](https://github.com/TwilitRealm/dusklight/graphs/contributors).

<br/>
<div align="center">
    <a href="https://github.com/encounter/aurora">
        <img src="assets/aurora-powered.png" alt="Powered by Aurora" width="800">
    </a>
</div>
