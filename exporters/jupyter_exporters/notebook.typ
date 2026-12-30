#import "@preview/callisto:0.3.1"
#set page(paper: "a4", margin: 2cm, numbering: "1")
#callisto.render(
  nb: path("notebook.ipynb"),
  ignore-wrong-format: true,
  handlers: (path: (file, ..args) => path(file)),
  cmarker: (raw-typst: false),
)
