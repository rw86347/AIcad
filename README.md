# AIcad

A native Apple Silicon macOS app that pairs a Grok chat pane with a live 3D OpenSCAD preview.

Left side: chat with Grok. Grok writes OpenSCAD.
Right side: SceneKit render of the compiled STL, with orbit, zoom, wireframe, dimensions, and export.

## Requirements

- macOS 14 or later, Apple Silicon
- Xcode 15 or later (Swift 5.9+)
- OpenSCAD, used as the compiler. This project looks for:
  - `/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD`
  - `/opt/homebrew/bin/openscad`
  - `/usr/local/bin/openscad`
  - `openscad` on `PATH`
- An xAI Grok API key

## Open the project

In Finder, open `Package.swift` with Xcode, or from Terminal:

```bash
cd ~/Dropbox/dev/AIcad
open Package.swift
```

Then press Run in Xcode.

Or build and launch from Terminal:

```bash
cd ~/Dropbox/dev/AIcad
swift run
```

## Build a double-clickable app

```bash
cd ~/Dropbox/dev/AIcad
./build-app.sh
open AIcad.app
```

`AIcad.app` is written next to this README. You can double-click it in Finder.

## Grok API key

Open **Settings** with **⌘,**.

Paste the key into the masked field and click **Save Key**. The key is stored in the macOS Keychain. If the Keychain is unavailable, it is stored in app preferences.

If no key is saved, AIcad uses the `XAI_API_KEY` environment variable. If that is not set either, it reads and trims `~/.ssh/openai.key`. If that file is missing, it reads the key listed under the `grok key:` label in `~/.ssh/openAI.keys`. Settings says which file the key was loaded from.

Default model: `grok-4.20-0309-reasoning` (fast reasoning that streams its thoughts live). You can pick another model or type one:

- `grok-4.7`
- `grok-4.7-latest`
- `grok-4.6`
- `grok-4.5`
- `grok-4.3`
- `grok-4.20-0309-reasoning`
- `grok-4.20-0309-non-reasoning`
- `grok-4.20-multi-agent-0309`

Requests go to `https://api.x.ai/v1/chat/completions`.

## Use

1. Type a description, for example “Phone stand with 60° tilt”.
2. Press **↩** or click **Send**. Press **⇧↩** to insert a newline.
3. Grok returns the full OpenSCAD model, and AIcad compiles it to STL and shows it.
4. Ask for changes such as “make it 5 mm taller”, “round the edges”, or “add screw holes”. The current code is sent with every request.
5. If OpenSCAD fails, click **Ask Grok to Fix**.
6. Open **OpenSCAD Code** to edit the source yourself, then click **Re-render**.

Menus and toolbar:

- **New Project** (⌘N)
- **Open .scad** (⌘O)
- **Save .scad** (⌘S), **Save .scad As…** (⇧⌘S)
- **Export STL** (⇧⌘E) and **Export 3MF**
- **Re-render** (⌘R)
- **Settings** (⌘,)

The preview supports drag to orbit, scroll to zoom, Reset View, and a solid/wireframe toggle. The grid is 10 mm minor and 50 mm major. Dimensions are shown in millimeters.

## Tests

```bash
cd ~/Dropbox/dev/AIcad
swift test
```

The tests cover binary and ASCII STL parsing and extraction of OpenSCAD code from Grok replies.

## Local IPC server

When AIcad launches it starts a small HTTP server on `127.0.0.1` only, default port `47821`. Change the port with the `AICAD_IPC_PORT` environment variable or in Settings. It stops when AIcad quits. It is not reachable from other machines.

| Method | Path | What it does |
| --- | --- | --- |
| GET | `/health` or `/status` | JSON status: busy/rendering state, model, OpenSCAD path, `sizeX`/`sizeY`/`sizeZ`, triangle count, last error, message count, and current `scadCode`. |
| GET | `/messages` | Chat history as JSON. |
| POST | `/prompt` | JSON `{"prompt":"...","wait":true}`. Sends the prompt through the same Grok and OpenSCAD pipeline as the chat pane. `wait` defaults to true; the response includes the assistant reply, `scadCode`, render stats, and any error. With `"wait": false` it returns 202 immediately. |
| POST | `/scad` | JSON `{"code":"..."}`. Replaces the OpenSCAD code, re-renders, and returns render stats or the error. |
| POST | `/clear` | Clears the chat and project. |
| GET | `/render.png` | PNG snapshot of the 3D viewport. Optional `width` and `height`, `angle=front\|iso\|top\|side\|back\|left`, or `yaw` and `pitch` in degrees. If no viewport is attached, falls back to an OpenSCAD PNG render. |

Examples:

```bash
curl -s http://127.0.0.1:47821/status
curl -s http://127.0.0.1:47821/messages
curl -s -X POST http://127.0.0.1:47821/prompt -H 'Content-Type: application/json' \
  -d '{"prompt":"Phone stand with 60 degree tilt","wait":true}'
curl -s -X POST http://127.0.0.1:47821/scad -H 'Content-Type: application/json' \
  -d '{"code":"$fn = 64;\ncube([20, 20, 10]);"}'
curl -s -X POST http://127.0.0.1:47821/clear
curl -s "http://127.0.0.1:47821/render.png?width=1200&height=900&angle=iso" -o preview.png
```

## Working indicator

While Grok is answering or OpenSCAD is rendering, AIcad shows a highlighted working banner at the bottom of the chat, a status pill in the toolbar, and a pill over the 3D view. Each shows a spinner, the current stage (for example "Asking Grok (grok-4.7)…"), a live elapsed timer, and a **Cancel** button.

## Live streaming

Grok responses are streamed (SSE). While Grok thinks, its thoughts appear in a collapsible "Thinking…" box in the chat, and the reply streams into the chat as it is written, next to the spinner, elapsed timer, and Cancel button.

## Visual self-review

"Visual Review" is on by default (chat header and Settings). After Grok writes a model and OpenSCAD renders it, AIcad captures an isometric snapshot of the 3D view and sends it to Grok with the dimensions and the original request. Grok inspects proportions, floating or missing geometry, smoothness, and fidelity to the request. If it returns a new OpenSCAD block, AIcad applies and re-renders it. This automatic pass runs at most once per prompt. **Review Render** in the chat header asks Grok to inspect the current render at any time. Over IPC, `POST /review` does the same.

## Saved context

Saving a `.scad` file also writes `<stem>.aicad.json` beside it, with the Grok model, the chat history (including visual-review critiques), and the last render dimensions and triangle count. The `.scad` file stays plain OpenSCAD. Opening a `.scad` file, or its `.aicad.json` sidecar, restores that chat history so later prompts continue with the full design background.


## Importing models and laser dots

Use **Import Model…** (File menu, ⌘I) or drop an STL, 3MF, OFF, AMF, SVG, DXF, or OBJ file onto the 3D view. OBJ files are converted to binary STL. Imported files are stored in the project's assets/ folder and copied when the project is saved elsewhere.

Use **Laser Dot** to mark the model surface. Colors cycle automatically through red, green, blue, yellow, cyan, magenta, and orange, or you can choose a color from the adjacent menu. Grok can also request a colored laser dot to clarify a location or direction.

Undo (⌘Z), Redo (⇧⌘Z), and **History** move through the unlimited history saved in the project's .aicad.json sidecar.

Additional local IPC endpoints:
- POST /import: {"path": "/path/to/model.stl"}
- POST /pin: {"label": "South side", "color": "green", "x": 0, "y": -40, "z": 60, "normalX": 0, "normalY": -1, "normalZ": 0, "sendToGrok": false}
- POST /pins/clear
- POST /undo, POST /redo
- GET /history
- POST /history: {"index": 0}
