"""Writes /usr/share/licenses/sources.txt: where the source of the Debian packages in this image is, and that of git and
pandoc, which are not Debian's. Debian keeps every version it has published at snapshot.debian.org. The release has the list
attached."""

import subprocess
from email.parser import Parser
from pathlib import Path
from urllib.parse import quote

lines = []
for record in Path("/var/lib/dpkg/status.d").iterdir():
    if record.suffix == ".md5sums":
        continue
    package = Parser().parsestr(record.read_text(), headersonly=True)
    # "Source: name (version)", where the source has another name or version than the package.
    source, _, version = package.get("Source", package["Package"]).partition(" ")
    version = version.strip("()") or package["Version"]
    lines.append((package["Package"], package["Version"], f"https://snapshot.debian.org/package/{source}/{quote(version, safe=':')}/"))
for name, word, link in (("git", 2, "https://www.kernel.org/pub/software/scm/git/git-{}.tar.xz"),
                         ("pandoc", 1, "https://github.com/jgm/pandoc/archive/refs/tags/{}.tar.gz")):
    version = subprocess.run([name, "--version"], capture_output=True, text=True, check=True).stdout.split()[word]
    lines.append((name, version, link.format(version)))
wide = [max(len(line[column]) for line in lines) for column in (0, 1)]
Path("/usr/share/licenses/sources.txt").write_text("".join(f"{p:{wide[0]}}  {v:{wide[1]}}  {link}\n" for p, v, link in sorted(lines)))
