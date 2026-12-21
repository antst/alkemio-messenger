# Collaboration fixtures

The fixtures use synthetic documents and client IDs. The dev tool pins Yjs, y-protocols, TipTap 3.11 and the Excalidraw Yjs fork 0.5.3. The Memo schema follows `client-web` at `fed85e3fe`. The Whiteboard fixtures use the fork's actual map codecs.

Run `npm ci` in this directory and `node generate.mjs` to regenerate the checked-in updates, relative position and wire frames. Run `make collab-conformance` from the workspace root to load Rust-produced updates back into TipTap and the Excalidraw fork. The web check validates the projected ProseMirror document and compares Yjs bytes before and after the read to catch destructive schema repair. It also checks the board's final fields and creation tombstone.

`make ci` uses the committed inputs without invoking Node or npm.
