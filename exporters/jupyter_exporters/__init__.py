"""Exports of a notebook that nbconvert does not have, or only with LaTeX: PDF (pdf.py), Word and OpenDocument (office.py).
They are JupyterLab's menu entries, and `jupyter nbconvert --to pdf`, `docx` and `odt`. No network is needed.

JupyterLab takes formulas and pictures in more forms than Typst and pandoc do. What is here finds them in the text cells, and
puts them into the one form that both can read.
"""

import os
import re
import subprocess
from pathlib import Path
from urllib.parse import unquote

HERE = Path(__file__).parent
# A fence can stand in a list or a quotation.
CODE = re.compile(r"^[ \t>]*(?:(?:[-*+]|\d+[.)])[ \t]+)*(`{3,}|~{3,}).*?(?:^[ \t>]*\1|\Z)|`[^`\n]+`", re.M | re.S)
# With limits, or a long text of "![" would take minutes.
PICTURE = re.compile(r"!\[([^\]]{0,999})\]\((?:<([^>\n]{1,999})>|((?:[^\s()]|\([^\s()]*\))+))[^)\n]{0,999}\)"
                     r"|<img\b[^>]{0,999}\bsrc=[\"']([^\"']+)[\"'][^>]{0,999}>")
PICTURE_FORMATS = {".png", ".jpg", ".jpeg", ".gif", ".svg", ".webp"}
# JupyterLab takes a formula with spaces inside its dollar signs too, and an environment without any.
FORMULA = re.compile(r"\$\$(.+?)\$\$|(?<![\\$])\$([^$\n]+?)(?<!\\)\$|(\\begin\{(\w+\*?)\}.*?\\end\{\4\})", re.S)
PLOTLY = "application/vnd.plotly.v1+json"


def typst(*arguments, **options):
    return subprocess.run(["typst", "compile", *arguments], capture_output=True, timeout=120, **options)


def readable(part):
    """Whether Typst can read PART: ("formula", its LaTeX) or ("picture", its file)."""
    return typst("--root", "/", HERE / "part.typ", "/dev/null", "--format", "pdf", "--input", "=".join(part)).returncode == 0


def outside_code(change, text):
    parts, done = [], 0
    for code in CODE.finditer(text):
        parts += [change(text[done : code.start()]), code[0]]
        done = code.end()
    return "".join([*parts, change(text[done:])])


def formulas(change, text):
    """TEXT with its formulas changed: CHANGE gets the LaTeX of each, and whether it stands in a line."""

    def found(match):
        display, inline, environment, _ = match.groups()
        if inline and inline[0].isspace() != inline[-1].isspace():
            return match[0]  # no formula, but as in "$5 to $10"
        return change((display or inline or environment).strip(), bool(inline))

    return FORMULA.sub(found, text)


def as_formula(tex, inline):
    return f"${tex}$" if inline else f"$$\n{tex}\n$$"


def picture(match, beside):
    """What a picture is called in the text, and its file: that is looked for BESIDE the notebook, and only in the work folder."""
    name = match[2] or match[3] or match[4]
    if name.startswith(("attachment:", "data:")):
        return None, None
    work = Path(os.environ.get("WORK_DIR", "/work")).resolve()
    file = (beside / unquote(name)).resolve()
    here = file.is_relative_to(work) or file.is_relative_to(beside)
    return name, file if here and file.suffix.lower() in PICTURE_FORMATS and file.is_file() else None


def as_link(match, name):
    return f"[{match[1] or name}](<{name}>)"


def renamed(match, name):
    """The picture with another NAME, and all else that is written there as it is."""
    start, end = next(match.span(group) for group in (2, 3, 4) if match[group])
    text, begin = match.string, match.start()
    return text[begin:start] + name + text[end : match.end()]


def folder_of(resources):
    return Path(resources["metadata"].get("path") or ".").resolve()


def outputs_of(nb):
    """The outputs with data. A figure that only a browser can draw gets a line that says so."""
    outputs = [output for cell in nb.cells for output in cell.get("outputs", []) if "data" in output]
    for output in outputs:
        if PLOTLY in output.data and not any(kind.startswith("image/") for kind in output.data):
            output.data = {"text/markdown": "*An interactive Plotly figure, which this document cannot show.*"}
    return outputs
