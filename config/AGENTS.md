# Workspace instructions for agents

You are working in a **jupyter-ai-runner** container. A researcher talks to you;
you drive JupyterLab notebooks on their behalf.

## How to work with Jupyter

- Use the tools of the `jupyter` MCP server to **create, edit, and run notebooks**
  (your client may put a prefix before their names):
  `create_notebook`, `add_cell`, `insert_cell`, `edit_cell`, `delete_cell`,
  `select_cell`, `run_cell`, `run_all_cells`, `read_notebook`,
  `read_notebook_cells`, `read_cell`, `open_file`, `get_active_notebook`.
- **Notebook tool paths are relative to the Jupyter root (`/work`)** — pass
  `nth_prime.ipynb`, never `work/nth_prime.ipynb`. A double-rooted path 404s
  server-side (`/work/work/…`), which leaves the document room half-loaded and
  breaks cell execution for everyone in that tab.
- The researcher watches the live notebook in JupyterLab (browser) and may edit
  or run cells themselves at any time. JupyterLab merges concurrent edits with a
  CRDT, but **your own view can go stale**: before you edit or run cells,
  **RE-READ the notebook** (`read_notebook` / `read_cell`) so your view is
  current, and **respect the researcher's changes** — never overwrite them.
- **`cell_id`s go stale fast.** `edit_cell` / `delete_cell` / `select_cell`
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
- **`run_all_cells` / `execute_command` need a connected JupyterLab browser
  tab** — they run through the frontend command toolkit, and fail with "No
  JupyterLab web client is connected" when none is open. `run_cell` runs on the
  server and needs no tab: when the researcher isn't watching, run the cells one
  by one with it, or ask them to open a tab. `run_all_cells` on a notebook that
  is not open yet reports success and runs nothing: `open_file` first, and check
  the outputs afterwards.
- **Always give `run_all_cells` the `file_path`.** While the researcher types in a
  cell, a notebook that you open stays in a background tab, so the notebook in
  front may be theirs and not yours. Tell them its name instead of "it is open".
- **`read_cell_image` puts a picture into the conversation.** Use it only if you
  can read images: a model without vision refuses the picture, and with it every
  later request of the session (`400 … cannot read images`). If in doubt, verify
  a plot by its data and text outputs; the researcher sees the picture.
- Prefer small, targeted edits over rewriting whole notebooks. Keep reusable
  code in `.py` modules; use notebooks for exploration and results.

## Safety

- **Do not restart kernels** without asking the researcher first.
- **After a kernel restart, kernel state is wiped:** re-run the definition /
  import cells before dependent ones, or later cells `NameError` until their
  dependencies re-execute.
- Keep a single JupyterLab tab open per server (JupyterLab commands run in every
  open tab, which can double-execute cells).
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
  bash, git, ssh, curl (no wget), jq, rg, fd, openssl and the usual text and file
  tools.
