"""The PDF export, with Typst and its package Callisto, which shows a notebook as JupyterLab does. It takes the place of
nbconvert's own, which needs pandoc and a LaTeX distribution.

Typst gives up on the first thing it cannot read. Where there is a formula or picture that it cannot, a second pass shows
that formula as it was written, and puts a link in the place of that picture.
"""

import shutil
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import nbformat
from nbconvert.exporters.exporter import Exporter

from . import HERE, PICTURE, as_formula, as_link, folder_of, formulas, outputs_of, outside_code, picture, readable, renamed, typst


class PDFExporter(Exporter):
    export_from_notebook = "PDF"
    output_mimetype = "application/pdf"

    def _file_extension_default(self):
        return ".pdf"

    def from_notebook_node(self, nb, resources=None, **kw):
        nb, resources = super().from_notebook_node(nb, resources, **kw)
        with tempfile.TemporaryDirectory() as folder:
            run = compiled(nb, outputs_of(nb), folder_of(resources), Path(folder))
        if run.returncode:
            raise RuntimeError(f"typst: {run.stderr.decode()}")
        return run.stdout, resources


def compiled(nb, outputs, beside, folder):
    """The notebook as Typst reads it, in FOLDER."""
    texts = [cell for cell in nb.cells if cell.cell_type == "markdown"]
    # Callisto runs what is in such a comment, which JupyterLab does not show.
    sources = [cell.source.replace("<!--raw-typst", "<!-- raw-typst") for cell in texts]
    parts, unreadable = {}, set()

    def with_picture(match):
        name, file = picture(match, beside)
        if not name:
            return match[0]
        if not file or name in unreadable:
            return as_link(match, name)
        copy = folder / f"picture-{len(parts)}"  # without an ending Typst looks at what is in it
        shutil.copyfile(file, copy)
        parts[name] = ("picture", str(copy))
        return renamed(match, copy.name)

    def with_formula(tex, inline):
        parts[tex] = ("formula", tex)
        if tex in unreadable:
            return f"`{tex}`" if inline else f"\n```latex\n{tex}\n```\n"
        return as_formula(tex, inline)

    (folder / "main.typ").write_text((HERE / "notebook.typ").read_text())
    for _ in range(2):
        parts.clear()
        for cell, source in zip(texts, sources, strict=True):
            cell.source = outside_code(lambda text: formulas(with_formula, PICTURE.sub(with_picture, text)), source)
        (folder / "notebook.ipynb").write_text(nbformat.writes(nb))
        run = typst("main.typ", "-", cwd=folder)
        if run.returncode == 0:
            break
        with ThreadPoolExecutor() as pool:
            unreadable = {name for name, fine in zip(parts, pool.map(readable, parts.values()), strict=True) if not fine}
        for output in outputs:  # one that has its plain text as well
            if {"text/latex", "text/plain"} <= set(output.data) and not readable(("formula", output.data["text/latex"].strip("$\n "))):
                del output.data["text/latex"]
    return run
