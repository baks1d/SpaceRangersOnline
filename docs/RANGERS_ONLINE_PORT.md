# Rangers Online port

This branch uses the Free Pascal port of Space Rangers HD as the gameplay base.
It preserves the original game's systems and runs on multiple platforms, while
the Godot prototype remains a separate experiment.

## Local game data and Universe mods

The client uses a player's installed game directory; the build artifact does not
include original game data. To launch the current Windows build against
the player's Steam installation:

```powershell
python tools/run.py --target=win64 --release --game-dir="C:\Program Files (x86)\Steam\steamapps\common\Space Rangers HD A War Apart"
```

When the installation contains a `Mods` directory, the port reads installed
Universe mod resources and their configured load order from that directory.
Mod discovery and load order are implemented in the port. Full compatibility
still needs a pass over scripts that depend on native DLLs or mod-specific
engine behavior.

## Multiplayer boundary

The first FPC integration is in `source/game/OnlineTurnSnapshot.pas`. After
`ProcessPlayerStarTurn` finishes the original simulation, it can capture the
star's ships, stable ship IDs, positions, orders and destinations. Captures are
off by default; set `RANGERS_ONLINE_CAPTURE=1` before launch. The worker publishes
a deep-copy snapshot under a lock, and `EncodeOnlineTurn`/`TryDecodeOnlineTurn`
use the versioned `ROS1` little-endian wire format. This path does not alter
turn calculations or render extra ships yet.

`source/game/OnlineMoveCommand.pas` adds a fixed-size `ROC1` command for move
and stop. At the start of a player-star turn, the opted-in client publishes
its move intent before the original simulation advances. A future host can
decode it and use `TryApplyOnlineMove` on its simulation thread: the helper
checks the turn, star, authenticated ship ID, sequence and finite coordinates,
then calls the original ship order and movement-path methods. Jump, landing,
combat and trading commands still need distinct validated messages.

The next integration must make the server own shared galaxy turns, receive
those commands, and broadcast authoritative snapshots. The FPC client needs
a transport and remote-pilot representation. Sessions must agree
on the game build and ordered mod manifest before joining so clients do not
run different Universe mod sets in one galaxy.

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

