#import "@preview/mitex:0.2.8": mitex
#set page(width: auto, height: auto, margin: 0pt)
#if "picture" in sys.inputs { image(sys.inputs.picture) } else { mitex(sys.inputs.formula) }
