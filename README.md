# HUBB Traffic

Autonomous AI traffic and route recording for the HUBB Assetto Corsa track.

## Requirements

- Assetto Corsa
- Content Manager and Custom Shaders Patch (CSP) with Lua app support

## Install the track

1. Clone the repository with Git LFS enabled, or update an existing clone:

   ```powershell
   git lfs install
   git clone https://github.com/hubbmods1/Traffic.git
   cd Traffic
   git lfs pull
   ```

2. Copy the track files from the repository root into the HUBB track folder under `assettocorsa/content/tracks/`. Keep `models.ini`, `surfaces.ini`, and all referenced `.kn5` files together in the same track folder.

## Install the Lua apps

Copy both app folders from `apps/lua/` into the Assetto Corsa installation's `apps/lua/` folder:

- `apps/lua/hubb_traffic` — traffic controller, bundled lane graph, and fallback seed path
- `apps/lua/hubb_recorder` — in-game road and destination recorder

Each app folder contains a matching Lua entry script and `manifest.ini` so CSP can register it as a Lua app.

## Use

1. Start a session on the HUBB track with AI cars available.
2. Open **HUBB Traffic** from the in-game app sidebar.
3. Use **Place AI cars on the graph**, choose a driving style, and press **START traffic**.
4. Open **HUBB Recorder** to record additional one-way road segments, mark parking spots, and mark destinations. Save the graph to `Documents/Assetto Corsa/hubb_graph.txt`. Marked parking spots are added as AI destinations.
5. In HUBB Traffic, select **Reload graph file** to load the recorded graph. A valid recorded graph takes priority over the bundled `graph_auto.txt`; remove or rename the recorded file to return to the bundled graph.

## Notes

- The track's large `.kn5` files are stored with Git LFS. A normal Git checkout without Git LFS downloads only pointer files.
- The traffic controller only controls up to the configured number of non-player AI cars. It does not replace Assetto Corsa's built-in AI for every grid car.
- Check the Lua app's in-game status text to see which graph was loaded and how many destinations are active.
