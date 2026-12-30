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
- **Draw plots with matplotlib**, not Plotly: a Plotly figure is no picture, and is missing where the notebook is
  exported. Verify a plot by its data and text outputs; the researcher sees the picture.
- Prefer small, targeted edits over rewriting whole notebooks. Keep reusable
  code in `.py` modules; use notebooks for exploration and results.

## Tools

**Everything you need is installed. Do not download tools:** no programs, browsers, fonts or installers, and no Python
packages for a job of your own.

| For | Use |
|---|---|
| Notebooks | the `jupyter` MCP server, see above |
| Python 3.14 | `python`, with numpy, scipy, matplotlib, plotly and pypdf |
| PDF, Word and other documents | `jupyter nbconvert`, `pandoc` and `pypdf`, see below |
| Files and text | bash, jq, rg, fd, tar, unzip and the usual text and file tools |
| Web and code | curl, openssl, and git over https |

- There is no `pip`, `apt`, compiler, Node.js, `wget` or ssh, no LaTeX or browser, and you are not root. Do not
  try to get them.
- **If something is missing,** find a way with what is here. If there is none, tell the researcher what is missing and
  what it is for, and let them decide.
- **Only a package that the researcher asks for or agrees to** is installed: `uv pip install <package>`, in a notebook
  `!uv pip install <package>`. It has to be a wheel. It goes to `/venv`, which notebooks and terminals run on, and is
  gone after a container restart. The image's own packages keep their version; if another one is really needed:
  `env -u UV_CONSTRAINT uv pip install <package>`, then restart the kernel. `uv pip list` shows only what was added, not
  the image's own packages.

## Export: PDF, Word and other formats

**1. Make the file** in `/work`, where the researcher finds it.

A notebook (writes `analysis.pdf` beside it):

```bash
jupyter nbconvert --to pdf analysis.ipynb
```

In the place of `pdf`: `docx` (Word), `odt` (OpenDocument), `latex`, `html`, `markdown`. It takes the notebook as it is saved,
with its outputs, and runs nothing: if outputs are missing or old, run the cells first. Do not use `pandoc` on a notebook,
which leaves out tables and pictures.

Any other document: write it as Markdown, and keep to this, or formulas and pictures are left out:

- no space inside the dollar signs of a formula: `$a^2$`, not `$ a^2 $`;
- `\begin{align}` and the like only between `$$` and `$$`;
- pictures as PNG, named from the folder of the document.

Then run one of these in that folder:

```bash
pandoc --fail-if-warnings report.md -o report.pdf --pdf-engine=typst -V papersize=a4
pandoc --fail-if-warnings report.md -o report.docx --reference-doc=/usr/share/pandoc/a4.docx --lua-filter=/usr/share/pandoc/docx.lua
pandoc --fail-if-warnings report.md -o report.odt --reference-doc=/usr/share/pandoc/a4.odt --to=/usr/share/pandoc/odt.lua
```

Keep the options: they make A4 pages, a PDF without LaTeX, formulas that LibreOffice can read, and tables with lines. If the command fails, it names the formula or picture that is
wrong: correct it. pandoc also writes `.pptx` and `.epub`, with `-s` `.html` and `.tex`, and reads such files:
`pandoc letter.docx -t markdown`.

**2. Check the file** before you hand it over. For a PDF, this prints its pages, pictures (SVG ones are not counted) and text:

```bash
python -c 'import sys, pypdf; p = pypdf.PdfReader(sys.argv[1]).pages; print(len(p), "pages,", sum(len(i.images) for i in p), "pictures"); print(*(i.extract_text() for i in p), sep="\n")' analysis.pdf
```

For the others, `pandoc analysis.docx -t markdown` shows what is in it. Look for warnings of step 1, formulas that stand there as source text
(`\frac`, `$`), missing pictures and tables, and errors in the outputs.

**3. Correct what is wrong** in a copy of the notebook, and export that. The researcher's own notebook stays as it is,
unless they ask.

An older note or script in the folder may describe another way, with LaTeX, Chromium or `webpdf`. Do not follow it.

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
