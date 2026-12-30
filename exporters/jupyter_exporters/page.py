"""The export to HTML: nbconvert's own, with a template of its own (templates/ruled/). `--template lab` is that of nbconvert."""

from nbconvert.exporters.html import HTMLExporter
from traitlets import default

from . import HERE


class RuledHTMLExporter(HTMLExporter):
    @default("template_name")
    def _template_name_default(self):
        return "ruled"

    @default("extra_template_basedirs")
    def _extra_template_basedirs_default(self):
        return [*super()._default_extra_template_basedirs(), str(HERE / "templates")]
