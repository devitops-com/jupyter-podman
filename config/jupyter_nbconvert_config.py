"""nbconvert's settings, for `jupyter nbconvert` and, by way of jupyter_server_config.py, for JupyterLab's menu."""
from jupyter_exporters import HERE

c = get_config()  # noqa: F821  (provided by Jupyter)

# LaTeX takes no SVG picture. nbconvert would have Inkscape make a PDF of it, which is not here: Typst does it as well.
c.SVG2PDFPreprocessor.command = [
    "typst", "compile", "--root=/", "--input=picture={from_filename}", str(HERE / "part.typ"), "{to_filename}"]
