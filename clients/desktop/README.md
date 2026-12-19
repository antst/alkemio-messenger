# Alkemio Desktop Shell (Linux & Windows — Qt 6.8 LTS / QML)

Native Linux and Windows desktop shell implementing the **Alkemio Clarity** design system (ADR-0013) over the shared Rust core.

## Requirements (Linux / Ubuntu 24.04)

- Qt 6.8 LTS (`Core`, `Gui`, `Widgets`, `Quick`, `QuickControls2`, `Svg`, `Multimedia`, `DBus`, `ShaderTools`, `Test`, `QuickTest`) — e.g. `~/.local/Qt/6.8.3/gcc_64` via `aqtinstall`
- `cmake`, `ninja-build`, `pkg-config`, `libgl1-mesa-dev`, `libxkbcommon-dev`, `libxcb-cursor0`, `libsecret-1-dev`, `libdbus-1-dev`, `libpipewire-0.3-dev`

## Build & Headless Test

```bash
cmake --preset linux-offscreen-test
cmake --build --preset linux-offscreen-test
ctest --preset linux-offscreen-test
```

## Headless Screenshot Capture

```bash
QT_QPA_PLATFORM=offscreen LIBGL_ALWAYS_SOFTWARE=1 \
  ./build/linux-offscreen/alkemio-desktop \
  --demo --scene signin --theme light --capture /tmp/signin-light.png
```

Supported `--scene` values: `signin`, `shell`. Supported `--theme` values: `light`, `dark`.
