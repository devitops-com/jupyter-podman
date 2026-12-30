"""The Launcher: an icon for every agent, and a chat that opens beside the notebook.

jupyter-app-launcher 0.3.3 puts icons into JupyterLab's Launcher that a file
describes (image/agents.sh, part_launcher). Here it also

- shows the logo of an icon in the section Console. JupyterLab takes the picture
  for that section from another field, which this extension leaves empty
  (its issue #87, closed without a change);
- reads the file at every load of the page and not once, so that an agent has its
  icon as soon as install-agent has installed it;
- reads it as plain data, and only from folders that are meant for settings: what
  is in the work folder may be somebody else's.

jupyterlab-chat 0.26.3 has the option "inSidePanel" for a new chat. The Launcher,
the command palette and the file browser's menu do not use it: here they do. The
chat's file is still made in the folder that the file browser shows, because an
agent works in the folder of its chat. And the panel's place is the right sidebar,
under a new name in the saved layout, which would put it back on the left.

jupyter-server-proxy 4.6.1 puts a web agent into a tab of the main area, without a
word on what it is. Here its panel has the type "Web Agent", so that JupyterLab's own
setting for the layout says where it goes, as for terminals
(config/labconfig/default_setting_overrides.json), and it comes to the front.

JupyterLab 4.7 asks at every export to HTML whether to sanitize it. With nbconvert 7.18 that shows <p> and <h2> as
text, so it is not asked here, and not done.

The build stops here if these lines have changed in a newer version.
"""

import hashlib
import json
import re
from pathlib import Path

VENV = Path("/opt/venv")
SERVER = VENV / "lib/python3.14/site-packages/jupyter_app_launcher"
LAB = VENV / "share/jupyter/labextensions"


def once(path: Path, pattern: str, new: str) -> None:
    source, count = re.subn(pattern, new, path.read_text())
    if count != 1:
        raise SystemExit(f"{path}: found {count} times, not once:\n{pattern}")
    path.write_text(source)


def rename(path: Path, users: list[Path]) -> Path:
    """Browsers keep a script for a year, by its name, which ends in its hash: another content needs another name."""
    old = path.name.split(".")[-2]
    new = hashlib.sha256(path.read_bytes()).hexdigest()[: len(old)]
    for user in users:
        source = user.read_text()
        if old not in source:
            raise SystemExit(f"{user}: does not name {path.name}")
        user.write_text(source.replace(old, new))
    return path.rename(path.with_name(path.name.replace(old, new)))


def bundle(extension: str, changes: list[tuple[str, str]]) -> None:
    package = LAB / extension / "package.json"
    entry = package.parent / json.loads(package.read_text())["jupyterlab"]["_build"]["load"]
    scripts = [p for p in entry.parent.glob("*.js") if re.search(changes[0][0], p.read_text())]
    if len(scripts) != 1:
        raise SystemExit(f"{extension}: found in {len(scripts)} scripts, not in one:\n{changes[0][0]}")
    for pattern, new in changes:
        once(scripts[0], pattern, new)
    script = rename(scripts[0], [entry])
    entry = rename(entry, [package])
    print(f"patched: {script}, {entry.name}")


once(SERVER / "handlers.py", r"\n +config_path\.append\(os\.getcwd\(\)\)(?=\n)", "")
once(
    SERVER / "handlers.py",
    r"\n( +)if not JupyterAppLauncher\.checked_data:\n",
    r"\n\1JupyterAppLauncher.config_data = []\n\1if True:\n",
)
once(SERVER / "utils.py", r"yaml\.CLoader", "yaml.CSafeLoader")
print(f"patched: {SERVER}")

# After Python, whose icon would otherwise come after the first agent's.
bundle(
    "jupyter_app_launcher",
    [
        (
            r"(\.add\(\{command:(\w+)\.id,category:[^{}]*),rank:(\w+)\}\)",
            r'\1,rank:\3+1,kernelIconUrl:\2.icon&&"data:image/svg+xml,"+encodeURIComponent(\2.icon)})',
        )
    ],
)
bundle(
    "jupyterlab-chat-extension",
    [
        (r"(\.add\(\{command:\w+\.CommandIDs\.createAndOpen,)(?=category:)", r"\1args:{inSidePanel:!0},"),
        (r"(command:\w+\.CommandIDs\.createAndOpen,args:\{isPalette:!0)(?=\})", r"\1,inSidePanel:!0"),
        (r"(\.CommandIDs\.createAndOpen,\{path:\w+)(?=\}\))", r"\1,inSidePanel:!0"),
        (r"(\.execute\(\w+\.CommandIDs\.createChat,)(\w+)(?=\))", r"\1{...\2,inSidePanel:!1}"),
        (
            r'(\.shell\.add\(\w+,)"left"(,\{rank:2e3\}\),\w+&&\w+\.add\(\w+,)"jupyter-chat"',
            r'\1"right"\2"jupyter-chat-right"',
        ),
    ],
)
bundle(
    "@jupyterhub/jupyter-server-proxy",
    [(r"(\w+)\.isAttached\?(\w+)\.activateById\(\1\.id\):\2\.add\(\1\)", r'\1.isAttached||\2.add(\1,"main",{type:"Web Agent"}),\2.activateById(\1.id)')],
)

STATIC = VENV / "share/jupyter/lab/static"
[core], [main] = STATIC.glob("jlab_core.*.js"), STATIC.glob("main.*.js")
once(
    core,
    r'if\("html"===\w+\.format&&\w+\)(?=\{let \w+=await \w+\.InputDialog\.getBoolean\(\{title:\w+\.__\("Export as HTML"\))',
    "if(!1)",
)
core = rename(core, [main])
main = rename(main, [STATIC / "index.html"])
print(f"patched: {core}, {main.name}")
