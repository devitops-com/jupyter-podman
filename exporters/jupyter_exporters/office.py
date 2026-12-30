"""The exports to Word and OpenDocument: pandoc makes them of nbconvert's HTML. Read by pandoc itself, a notebook would lose
its HTML tables, among them those of pandas, its <img> pictures and the formulas in its outputs.

The pictures are in the HTML, so pandoc needs no file and no network, and gets neither: a notebook can come from anyone, and name
any file. --sandbox sees to it, but not in odt.lua, which has its --variable=notebook for it.
"""

import base64
import html
import re
import subprocess

from nbconvert.exporters.exporter import Exporter
from nbconvert.exporters.html import HTMLExporter
from PIL import Image, UnidentifiedImageError

from . import PICTURE, as_formula, as_link, folder_of, formulas, outputs_of, outside_code, picture, renamed


class WordExporter(Exporter):
    export_from_notebook = "Word"
    pandoc_options = ["--to=docx", "--lua-filter=/usr/share/pandoc/docx.lua"]
    output_mimetype = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    def _file_extension_default(self):
        return ".docx"

    def from_notebook_node(self, nb, resources=None, **kw):
        nb, resources = super().from_notebook_node(nb, resources, **kw)
        run = subprocess.run(
            ["pandoc", "--sandbox", "--from=html+tex_math_dollars", *self.pandoc_options,
             f"--reference-doc=/usr/share/pandoc/a4{self.file_extension}", "--output=-"],
            input=as_html(nb, folder_of(resources)).encode(), capture_output=True, timeout=120)
        if run.returncode:
            raise RuntimeError(f"pandoc: {run.stderr.decode()}")
        if run.stderr:
            self.log.warning("pandoc: %s", run.stderr.decode().strip())
        return run.stdout, resources


class OpenDocumentExporter(WordExporter):
    export_from_notebook = "OpenDocument"
    # pandoc's odt, with formulas that LibreOffice can read.
    pandoc_options = ["--to=/usr/share/pandoc/odt.lua", "--variable=notebook"]
    output_mimetype = "application/vnd.oasis.opendocument.text"

    def _file_extension_default(self):
        return ".odt"


def picture_type(file):
    """By what is in it: its name may say something else. None for what is no picture."""
    if file.suffix.lower() == ".svg":
        return "image/svg+xml"
    try:
        with Image.open(file) as opened:
            return opened.get_format_mimetype()
    except UnidentifiedImageError:
        return None


def as_html(nb, beside):
    def with_picture(match):
        name, file = picture(match, beside)
        if not name:
            return match[0]
        kind = file and picture_type(file)
        if not kind:
            return as_link(match, name)
        return renamed(match, f"data:{kind};base64,{base64.b64encode(file.read_bytes()).decode()}")

    def made_readable(text):
        return outside_code(lambda text: formulas(as_formula, PICTURE.sub(with_picture, text)), text)

    for cell in nb.cells:
        if cell.cell_type == "markdown":
            cell.source = made_readable(cell.source)
    for output in outputs_of(nb):
        for kind in {"text/latex", "text/markdown"} & set(output.data):
            output.data[kind] = made_readable(output.data[kind])
    # pandoc colours the code itself, where it is told the language.
    language = html.escape(nb.metadata.get("language_info", {}).get("name", "python"))
    exporter = HTMLExporter(
        template_name="basic", exclude_input_prompt=True, exclude_output_prompt=True, exclude_anchor_links=True,
        filters={"highlight_code": lambda source, **_: f'<pre class="{language}">{html.escape(source)}</pre>'})
    page = exporter.from_notebook_node(nb)[0]
    # pandoc looks for formulas in code too: in <pre> without <code>, and in <code> in a line, but not past a comment.
    page = re.sub(r"<code\b.*?</code>", lambda code: code[0].replace("$", "$<!-- -->"), page, flags=re.S)
    return re.sub(r"<pre\b[^>]*>", r"\g<0><code>", page).replace("</pre>", "</code></pre>")
