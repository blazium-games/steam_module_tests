# steam_module_tests

Autowork integration tests for the native Blazium [`steam`](https://github.com/blazium-games/blazium/tree/blazium-dev/modules/steam) module.

Live Steamworks scenarios are gated on environment variables so CI and local clones can run smoke tests without a Steam client or credentials.

## Requirements

- Blazium editor build with:
  - `module_steam_enabled=yes`
  - `module_autowork_enabled=yes`
- Steam client running (for live tests)
- `steam_api64.dll` (Windows) / `libsteam_api.so` (Linux) beside the Blazium binary — copy from the [Steamworks SDK](https://github.com/blazium-games/steamworks); do not commit the redistributable into this repo

Build Blazium from the [`blazium-dev`](https://github.com/blazium-games/blazium/tree/blazium-dev) branch:

```powershell
cd path\to\blazium
python -m SCons module_steam_enabled=yes module_autowork_enabled=yes platform=windows target=editor tests=yes windows_subsystem=console -j8
```

## Setup

```powershell
git clone https://github.com/blazium-games/steam_module_tests.git
# sibling to blazium/
```

Defaults use Valve's Spacewar test AppID (`480`) via `steam_appid.txt`. For your own title, override `GAME_STEAM_ID` in a local `.env` (see `.env.example`).

For interactive e2e (`main.tscn`), copy `.env.example` to `.env` and fill achievement/stat/item IDs plus `STEAM_AUTH_URL` if using a local auth backend (e.g. `steam-auth-golang`).

## Running tests

From the project root:

```powershell
..\blazium\bin\blazium.windows.editor.tests.x86_64.exe --headless -s run_tests.gd
```

### Test tiers

| Tier | Env vars | Description |
|------|----------|-------------|
| Smoke | *(none)* | Class registration and availability — no Steam client required |
| Live init | `STEAM_LIVE_TESTS=1` | `Steam.initialize` against Spacewar / your AppID |
| Full e2e | `.env` + Steam client | Run `main.tscn` — auth, achievements, stats, inventory |

```powershell
$env:STEAM_LIVE_TESTS = "1"
..\blazium\bin\blazium.windows.editor.tests.x86_64.exe --headless -s run_tests.gd
```

Missing module/DLL/Steam client reports as Autowork `pending`, not hard failures.

Exit code equals the Autowork failure count (`0` = success).

## Project layout

```
steam_module_tests/
├── .autoworkconfig.json   # Autowork discovery (tests/test_*.gd)
├── .env.example           # Template for live e2e
├── run_tests.gd           # Headless entry point
├── main.gd / main.tscn    # Interactive e2e harness
├── steam_appid.txt        # Default AppID 480 (Spacewar)
├── project.godot
└── tests/
    └── test_steam_smoke.gd
```

## License

MIT — see [LICENSE](LICENSE).
