# Rangers Online port

This branch uses the Free Pascal port of Space Rangers HD as the gameplay base.
It preserves the original game's systems and runs on multiple platforms, while
the Godot prototype remains a separate experiment.

## Local game data and Universe mods

The client uses a player's installed game directory; the build artifact does not
include original game data. To launch a local build against the GOG installation
used during development:

```powershell
python tools/run.py --target=win64 --release --game-dir="C:\GOG Games\Space Rangers HD A War Apart"
```

The installation already contains a `Mods` directory and its `ModCFG.txt`, so
the port can read the installed Universe mod resources from that directory.
Mod discovery and load order are implemented in the port. Full compatibility
still needs a pass over scripts that depend on native DLLs or mod-specific
engine behavior.

## Multiplayer boundary

The FPC port has no online session or authoritative server yet. The initial
network design is to keep the game client responsible for presentation and
input, and have a server validate commands and own shared galaxy state. Each
session must agree on the game build and an ordered mod manifest before joining.
This avoids clients running different Universe mod sets in the same galaxy.

The existing Godot prototype's WebSocket message names are a reference for the
first protocol: `auth`, `ship_state`, `chat`, and `request`. The FPC client still
needs a transport adapter and in-game remote-pilot representation before those
messages become gameplay.

## Ground battles

The FPC port retains the original battle integration points in
`source/game/Robot.pas`, but the original robot engine is not loaded. For now,
the fallback records a victory; MatrixGame integration and real battle outcome
synchronization remain follow-up work. MatrixGame's original DirectX renderer
cannot be assumed to run on every platform without a renderer port.

## Build artifact

The `Rangers Online Windows build` workflow produces a Windows x86_64 client
package without running the repository's unit-test suite. It still requires a
Space Rangers HD installation at launch time; game data is not bundled.

