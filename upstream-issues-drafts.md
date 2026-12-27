# Upstream issue drafts

Drafts for issues/comments against the packages this container pins. Dupe-checked
2026-12-26 via GitHub issue search against the owning repos. Environment for all
repros: `jupyter-ai==3.3.0`, `jupyter-ai-tools==0.8.0`,
`jupyter_server_documents==0.3.3`, JupyterLab 4.7.0, Python 3.14.

Already covered upstream — **no drafts needed**: the room-teardown crash
(`AttributeError` in `YRoomFileAPI.stop()`) is jupyter-server-documents **#268**,
fixed by open PR **#295**, which `container/patches/jsd295_hotfix.py` vendors at
image build until a release includes it; room content-load failures are **#269**
(open PR).

---

## 1. jupyter-ai-tools — `file_path` docstrings never say what they are relative to; a double-rooted path silently creates a half-loaded room

Repo: `jupyter-ai-contrib/jupyter-ai-tools` (0.8.0, latest).
Dupe check: none. #73/#74/#75 (closed) are path-handling fixes in other
respects; #45 (open) is `get_file_id()` absolute paths — different bug.

Body:

> The notebook tools document their path argument as
> "file_path: The relative path to the notebook file"
> (`jupyter_ai_tools/toolkits/notebook.py`, lines 147, 391, 414, 430, 509) —
> without saying relative to *what*. The sibling toolkit does say it:
> `toolkits/jupyterlab.py:16` ("Path to the file relative to jupyter root") and
> normalizes with `os.path.relpath(file_path, root_dir)` (line 28).
>
> An agent reading only the notebook docstrings guessed workspace-relative
> paths and passed e.g. `work/nb.ipynb` while the Jupyter server root was
> already the workspace dir. The server then resolved
> `<root>/work/nb.ipynb` → 404, with no actionable error anywhere.
>
> Observed consequences of one such path (production repro, 2026-12-26):
> - the JSD room for that path initializes, its content load 404s
>   (`Task exception was never retrieved … tornado.web.HTTPError: 404`), and
>   the room stays half-loaded (the watch/save task never starts);
> - every frontend `run_cell` for that tab stalls
>   (`Command 'jupyterlab-ai-commands:run-cell' failed: Command timed out`);
> - browser tabs auto-restored for the bogus session 404 the same path;
> - freeing the room later crashes teardown (jupyter-server-documents#268) and
>   leaks the room.
>
> Proposal: (a) state the base in every `file_path` docstring and give an
> example ("relative to the Jupyter server root, e.g. `nb.ipynb`"); (b) better,
> validate the resolved path against the server root and return an actionable
> error (with the root and a listing) instead of letting the room half-load.

Priority: high — silently breaks the agent workflow's main path.

## 2. jupyter-ai-tools — `get_cell_id_from_index` raises a misleading `ValueError` for the id-less default cell and for out-of-range indices

Repo: `jupyter-ai-contrib/jupyter-ai-tools`.
Dupe check: PR #54 (merged 2026-11-03, shipped in 0.8.0) fixes lookup by
*displayed* cell numbers — a different case; the misleading error still
reproduces on 0.8.0.

Body:

> The default cell created by `create_notebook` has no `id`.
> `get_cell_id_from_index` raises `ValueError: No cell_id found…` both for that
> id-less cell and for an out-of-range index, with messages indistinguishable
> from each other and from a stale-id mistake. Agents then retry-loop or
> compute wrong indices. Proposal: distinguish the cases (return `None` or raise
> `IndexError` with a message that says which occurred), document the id-less
> default cell, or assign ids at creation.
>
> Workaround in the wild (ours): skip the tool and take ids from
> `read_notebook_cells`, or work by index with `insert_cell`.

## 3. jupyter-server-documents — unguarded `crypto.randomUUID()` breaks Shift+Enter on non-secure origins

Repo: `jupyter-ai-contrib/jupyter-server-documents` (0.3.3, latest).
Dupe check: none (0 hits for `randomUUID`).

Body:

> `src/index.ts:147` calls `crypto.randomUUID()` unguarded to tag request ids
> (server-side FIFO execution ordering). `crypto.randomUUID` only exists in a
> **secure context** (https / localhost / 127.0.0.1). On
> `http://<lan-ip>:8888` it is `undefined`, so pressing Shift+Enter throws a
> `TypeError` in the extension and the execute request never reaches the
> kernel — edits still sync, and nothing user-visible explains the failure.
> Repro: open JupyterLab over a LAN IP (not localhost), run any cell.
> Proposal: guard with a fallback id (e.g. `crypto.getRandomValues`-based v4 or
> a counter), or fail with an actionable message pointing at the secure-context
> requirement.
>
> Workaround today: browse via `localhost`/`127.0.0.1` or an ssh tunnel.

Priority: high — a whole "running cells does nothing" class on LAN-IP setups.

## 4. jupyter-server-documents — a client pinned to a dead room id gets an uncaught 500 and never re-syncs (stuck busy)

Repo: `jupyter-ai-contrib/jupyter-server-documents` (0.3.3, latest).
Dupe check: none found.

Body:

> A tab whose room id no longer resolves can never re-establish its
> collaboration connection: `GET /api/collaboration/room/<room-id>` reaches
> `yroom_ws.py prepare()` (line 76), which raises on the missing file id — but
> the exception escapes as an uncaught **500** ("Uncaught exception GET
> /api/collaboration/room/… : tornado.httpclient.HTTPClientError: HTTP 404: No
> file with ID …"), not a clean 404. The client keeps retrying the dead id;
> its UI freezes on the last synced state (kernel indicator stuck *Busy* while
> the server kernel is idle) and the only recovery is closing the tab.
>
> Repro (production, 2026-12-26): a room's file id stopped resolving while a
> browser tab still held the old room id; the tab's reconnect loop logged
> `500 GET /api/collaboration/room/json:notebook:<uuid> … No file with ID`
> twice in a row while a freshly opened tab on a new room id worked fine.
>
> Proposal: return a clean 404 from `prepare()` and have the frontend recreate
> or rejoin a room for the document instead of pinning to the dead id.
>
> Context for triage: two back-to-back kernel restarts on a *healthy* room
> recover in under a second (our browser harness scenario S5), so
> restart-desync (#335/#343) was NOT reproducible on a healthy room; the
> stuck-busy state we observed correlated with this dead-room-id pinning.

## 5. Comment on jupyter-server-documents #331 — zombie rooms and auto-restore

Our observation to add: the `json:notebook:<uuid>` room persists server-side
across all client disconnects; every new client auto-restores tabs from those
zombie server-side sessions (a fresh headless browser opened unrelated
notebooks unprompted). Combined with #331 (rooms not freed with in-flight
executions) and the #268 teardown crash, rooms accumulate until server
restart. If the comment falls outside #331's scope, promote to its own issue at
filing time.

## 6–9. Federation singleton version-range drift warnings (low priority — console noise)

Four `Unsatisfied version … from … of shared singleton module` warnings on a
healthy JupyterLab load (inventoried automatically by our browser harness,
scenario S1). Each is an extension declaring a range that excludes the version
the core/other extension actually provides; widening the range to the provided
singleton is the fix. Owners to confirm at filing time:

| Warning (required by → provided) | Owner |
|---|---|
| `@jupyter/react-components ~0.16.6` → core 0.17.1 | jupyterlab-chat-extension |
| `@jupyter/ydoc ^3.0.0-a3` → core 4.0.0 | nbdime-jupyterlab 3.0.4 |
| `@jupyter/chat ~0.17.0` → 0.26.3 | @jupyter-ai/chat-commands 0.0.4 |
| `@jupyter/ydoc ^1.0.2` → 4.0.0 | transitive dep in the server-documents bundle (its own package.json declares `^3.0.0 \|\| ^4.0.0`) |

## 10. jupyter-server-documents — stale per-cell execution markers shared through the room: every client renders all cells busy on open, Run stops responding

Repo: `jupyter-ai-contrib/jupyter-server-documents` (0.3.3, latest); suspect
also `jupyterlab_notebook_awareness` (0.2.0) for where the state is cached.
Dupe check: none found.

Body:

> After a wedge (observed after kernel restarts plus an interrupt during an
> in-flight execution), the room carries stale per-cell "execution in
> progress" state: **every client that opens the document renders all code
> cells with the `[*]:` prompt marker** (`.jp-InputPrompt` text `[*]:`) while
> the kernel is idle and the top execution indicator reads *Idle* — the two
> signals disagree — and the Run controls do not respond (the frontend
> believes an execution is in flight).
>
> The state is shared and survives everything a client can do: kernel restarts
> (server-side logs confirm restarts; kernel `execution_state` stays `idle`),
> a REST `/api/kernels/<id>/interrupt` (204), closing and reopening tabs, and
> completely fresh browser clients (our headless probe inherited 5/6 stale
> markers on open — screenshot
> `container/tests/browser/artifacts/probe-cells-nth-prime.png`).
>
> There is no server-side lever to clear it: the collaboration endpoint is
> websocket-only and room deletion has no REST surface (DELETE on the room
> route 500s via the same uncaught path as draft #4). The only recovery
> observed is restarting the server process.
>
> Repro sketch: run a long cell, interrupt it mid-flight, restart the kernel,
> then open the document in any client — markers persist across all of the
> above. (On a healthy room the same sequences clear in <1 s; browser harness
> scenarios S2/S3/S5 now assert zero stale `[*]` markers after runs and
> restarts, and pass on healthy rooms.)
>
> Observation (correlation, not proven cause): the wedge occurred in a session
> where the researcher was concurrently editing/running/interrupting cells in
> the browser while an agent's server-side session edited the same notebook.
> When notebook operations were left to the agent alone, no recurrence across
> ~15 controlled sequences (restarts, mid-flight interrupts, fresh clients)
> over two container runs. Two edit paths (client + server) interleaved with
> restarts is the remaining untested combination.
>
> Proposal: reconcile per-cell execution state against kernel `execution_state`
> on client attach and on kernel restart (clear pending markers when the
> kernel is idle), and/or clear markers when a room is freed/recreated.