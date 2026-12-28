"""What the agent opens stays in the background: jupyter-ai-tools 0.8.0.

Its tools open a notebook in front, with the keyboard, wherever the researcher is
typing; and "run all cells" runs whichever notebook is in front. So:

- open_file, which create_notebook and run_all_cells use too, opens with
  jupyterlab-ai-commands:open-file, whose option "background" is made for this.
- run_all_cells runs the notebook that it is given, on the server, as JupyterLab
  does here for the researcher's Run: jupyter-server-documents runs the cell and
  writes the outputs. One cell after the other, up to one that fails.

And both run_cell and run_all_cells take the notebook's full path too, which
create_notebook answers with. JupyterLab would look for it below /work, and put
the error in front of the researcher.

The build stops here if these lines have changed in a newer jupyter-ai-tools.
"""

# The lines below are in part code of jupyter-ai-tools, whose licence is:
#
# BSD 3-Clause License
#
# Copyright (c) 2025, Project Jupyter
# All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions are met:
#
# 1. Redistributions of source code must retain the above copyright notice, this
#    list of conditions and the following disclaimer.
#
# 2. Redistributions in binary form must reproduce the above copyright notice,
#    this list of conditions and the following disclaimer in the documentation
#    and/or other materials provided with the distribution.
#
# 3. Neither the name of the copyright holder nor the names of its
#    contributors may be used to endorse or promote products derived from
#    this software without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
# AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
# DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
# FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
# DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
# SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
# CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
# OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

from pathlib import Path

BASE = Path("/opt/venv/lib/python3.14/site-packages/jupyter_ai_tools")

RELATIVE = """    if file_path:
        file_path = adapter._disk._session_path(file_path)
"""

CHANGES = [
    (
        BASE / "toolkits/jupyterlab.py",
        """    return await execute_command("docmanager:open", {"path": file_path})
""",
        """    return await execute_command(
        "jupyterlab-ai-commands:open-file", {"filePath": file_path, "background": True}
    )
""",
    ),
    *(
        (BASE / "toolkits/jupyterlab.py", line, RELATIVE + line)
        for line in (
            "    return await adapter.run_cell(cell_id, file_path, username, timeout, write_outputs)\n",
            "    return await adapter.run_all_cells(file_path, timeout, write_outputs)\n",
        )
    ),
    (
        BASE / "adapters/notebook.py",
        """        from jupyterlab_commands_toolkit.tools import execute_command

        from ..toolkits.jupyterlab import open_file

        if not write_outputs:
            if not file_path:
                raise ValueError("file_path is required when write_outputs is False")
            return await self._disk.run_all_cells(file_path, timeout, write_outputs)
        if file_path:
            result = await open_file(file_path)
            if not result.get("success"):
                return result
        result = await _run_with_timeout(
            execute_command("notebook:run-all-cells"), timeout, "Run all cells started"
        )
        if file_path and no_web_client(result):
            return await self._disk.run_all_cells(file_path, timeout, True)
        return result
""",
        """        from jupyter_server_documents.rooms.ynotebook_room import _source_hash

        from ..toolkits.jupyterlab import open_file
        from ..utils import get_room

        if not file_path:
            raise ValueError("file_path is required: the notebook to run")
        if not write_outputs:
            return await self._disk.run_all_cells(file_path, timeout, write_outputs)
        result = await open_file(file_path)
        if not result.get("success"):
            return result
        file_id = await get_file_id(normalize_filepath(file_path))
        room = await get_room(f"json:notebook:{file_id}")
        notebook = await room.get_jupyter_ydoc()
        cells = [
            cell
            for cell in notebook.ycells
            if cell["cell_type"] == "code" and str(cell["source"]).strip()
        ]

        async def run_in_order():
            for _ in range(600):  # a notebook just opened gets its kernel in a moment
                if room._kernel_client is not None:
                    break
                await asyncio.sleep(0.1)
            status = {}
            for cell in cells:
                cell["execution_count"] = None
                source_hash = _source_hash(str(cell["source"]))
                await room.execute_cell(cell["id"], source_hash, clear_outputs=True)
                while cell["execution_state"] != "idle":
                    await asyncio.sleep(0.1)
                for _ in range(20):  # the number comes just after "idle", or never
                    if cell["execution_count"] is not None:
                        break
                    await asyncio.sleep(0.1)
                if any(output["output_type"] == "error" for output in cell["outputs"]):
                    status[cell["id"]] = "error"
                elif cell["execution_count"] is None:  # the kernel was connected anew
                    status[cell["id"]] = "interrupted"
                else:
                    status[cell["id"]] = "ok"
                if status[cell["id"]] != "ok":
                    break
            return {"success": True, "result": {"status_by_cell_id": status}}

        timeout = _MAX_TIMEOUT if timeout is None else min(timeout, _MAX_TIMEOUT)
        return await _run_with_timeout(run_in_order(), timeout, "Run all cells started")
""",
    ),
]

for path, old, new in CHANGES:
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"{path}: found {source.count(old)} times, not once:\n{old}")
    path.write_text(source.replace(old, new))
    print(f"patched: {path}")
