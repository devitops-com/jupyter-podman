# Workspace instructions for agents

You are working in a **jupyter-ai-runner** container. A researcher talks to you;
you drive JupyterLab notebooks on their behalf.

## How to work with Jupyter

- Use the tools of the `jupyter` MCP server to **create, edit, and run notebooks**
  (your client may put a prefix before their names):
  `create_notebook`, `add_cell`, `insert_cell`, `edit_cell`, `delete_cell`,
  `run_cell`, `run_all_cells`, `read_notebook`, `read_notebook_cells`,
  `read_cell`, `open_file`, `get_active_notebook`.
- **What you open stays in a background tab.** The researcher clicks the tab to
  see it, so tell them the notebook's name. `get_active_notebook` is about what
  they look at, not about yours. Always give `file_path`: the notebook you mean.
- **Notebook tool paths are relative to the Jupyter root (`/work`)** — pass
  `nth_prime.ipynb`, never `work/nth_prime.ipynb`. A double-rooted path 404s
  server-side (`/work/work/…`), which leaves the document room half-loaded and
  breaks cell execution for everyone in that tab.
- The researcher watches the live notebook in JupyterLab (browser) and may edit
  or run cells themselves at any time. JupyterLab merges concurrent edits with a
  CRDT, but **your own view can go stale**: before you edit or run cells,
  **RE-READ the notebook** (`read_notebook` / `read_cell`) so your view is
  current, and **respect the researcher's changes** — never overwrite them.
- **`cell_id`s go stale fast.** `edit_cell` / `delete_cell` / `run_cell`
  address cells by `cell_id`, and ids change whenever cells are added, removed,
  or rewritten — by you *or* the researcher. Never reuse an id from an earlier
  read: `read_notebook` (or `read_notebook_cells`) **immediately before** the
  edit and use the ids from that fresh result. On "cell not found", re-read and
  retry — never fall back to editing the `.ipynb` file on disk (an open
  JupyterLab session won't see disk edits, and the CRDT session will clobber
  them on the next save). The **default cell from `create_notebook` has no
  id**, and `get_cell_id_from_index` raises a misleading
  `ValueError: No cell_id found…` both for that cell and for an out-of-range
  index — skip that tool: take ids from a fresh `read_notebook_cells` (it
  returns each cell's id) or work by index with `insert_cell`.
- After running cells, read the outputs (`read_cell`) to verify the result:
  check the execution count, error outputs, and the printed/returned data.
- **`run_all_cells` and `open_file` need JupyterLab open in a browser**, and fail
  with "No JupyterLab web client is connected" when it is not. `run_cell` needs
  none: run the cells one by one with it then.
- **`run_all_cells` stops at the first cell that is not `ok`:** `error`, or
  `interrupted`, which may not have run. After 10 seconds it answers `timed_out`:
  the cells still run, one after the other, so do not start them again, and read
  the outputs later.
- Verify a plot by its data and text outputs; the researcher sees the picture.
- Prefer small, targeted edits over rewriting whole notebooks. Keep reusable
  code in `.py` modules; use notebooks for exploration and results.

## Safety

- **You cannot restart a kernel.** Ask the researcher to: *Kernel → Restart Kernel*.
- **After a kernel restart, kernel state is wiped:** re-run the definition /
  import cells before dependent ones, or later cells `NameError` until their
  dependencies re-execute.
- Keep a single JupyterLab tab open per server: with two, the one that did not run
  the cells may answer, and you are told of an error that is none.
- Use version control so the researcher can review and undo your changes.

## Internet

- This container has **full internet access**. Fetch web content with your
  client's fetch tool or `curl`. A web search that runs on the model's server may
  be unavailable.

## Environment

- Python 3.14. Installed: numpy, scipy, matplotlib, plotly. Jupyter root
  directory: `/work`.
- **Install Python packages with `uv pip install <package>`** (in a notebook:
  `!uv pip install <package>`). They go to `/venv`, the venv that notebooks and
  terminals run on, and are gone after a container restart. There is no `pip`,
  and `uv pip list` shows only what was added, not the packages above. Packages
  of the image keep their version; if another one is really needed:
  `env -u UV_CONSTRAINT uv pip install <package>`, then restart the kernel.
- You are not root, and the image has no `apt`, no compiler and no Node.js:
  only packages that come as wheels can be installed. The tools at hand are
  bash, git (over https: there is no ssh), curl (no wget), jq, rg, fd, openssl and the usual text and file
  tools.
