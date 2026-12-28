"""chat.py PERSONA TEXT EXPECTED: send TEXT to an agent in JupyterLab's chat panel, as the panel does (a message in the
chat's live document), and wait until its answer contains EXPECTED. PERSONA: a class such as OpenCodeAcpPersona, or default: the one
that the page names, which the panel's picker takes. Runs in the container, against its own server without a token."""
import asyncio
import json
import os
import re
import sys
import time
import urllib.request
import uuid
from http.cookies import SimpleCookie

from jupyterlab_chat.ychat import YChat
from pycrdt import Map, YMessageType, create_sync_message, create_update_message, handle_sync_message
from tornado.httpclient import HTTPRequest
from tornado.websocket import websocket_connect

SERVER = "localhost:8888"
WAIT_S = 60
persona, text, expected = sys.argv[1:4]
target = f"jupyter-ai-personas::jupyter_ai_acp_client::{persona}"
path = f"chat-{uuid.uuid4().hex[:8]}.chat"

with urllib.request.urlopen(f"http://{SERVER}/lab") as page:
    cookies = SimpleCookie("; ".join(page.headers.get_all("Set-Cookie")))
    settings = re.search(r'<script id="jupyter-config-data"[^>]*>(.*?)</script>', page.read().decode(), re.DOTALL)
if persona == "default":
    target = json.loads(settings[1])["jupyter_ai_default_persona"]
headers = {"Cookie": f"_xsrf={cookies['_xsrf'].value}", "X-XSRFToken": cookies["_xsrf"].value}


def call(method, url, body=None):
    request = urllib.request.Request(f"http://{SERVER}{url}", method=method, headers=headers | {"Content-Type": "application/json"},
                                     data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(request) as reply:
        return json.loads(reply.read() or b"null")


async def answers(chat, since):
    """The agent's messages, once one of them has what is expected, or the time is over."""
    end = time.monotonic() + WAIT_S
    while True:
        said = [m.body for m in chat.get_messages() if m.sender == target and m.time >= since]
        if any(expected in body for body in said) or time.monotonic() > end:
            return said
        await asyncio.sleep(0.25)


async def main():
    call("PUT", f"/api/contents/{path}", {"type": "file", "format": "text", "content": "{}"})
    room = f"text:chat:{call('POST', f'/api/fileid/index?path={path}')['id']}"
    ws = await websocket_connect(HTTPRequest(f"ws://{SERVER}/api/collaboration/room/{room}", headers=headers), max_message_size=2**27)
    chat = YChat()
    doc = chat._ydoc
    await ws.write_message(create_sync_message(doc), binary=True)
    synced = asyncio.Event()

    async def receive():
        while (message := await ws.read_message()) is not None:
            if message[0] == YMessageType.SYNC:
                if reply := handle_sync_message(message[1:], doc):
                    await ws.write_message(reply, binary=True)
                synced.set()

    receiving = asyncio.create_task(receive())
    await asyncio.wait_for(synced.wait(), 10)
    await asyncio.sleep(2)  # the server sets up the chat's agents
    loop = asyncio.get_running_loop()
    changes = doc.observe(lambda event: loop.call_soon_threadsafe(
        asyncio.ensure_future, ws.write_message(create_update_message(event.update), binary=True)))
    sent = time.time()
    # In one piece: the server reads whom a message is for when it arrives.
    chat._ymessages.append(Map({"id": uuid.uuid4().hex, "type": "msg", "body": text, "sender": "tester", "time": sent,
                                "raw_time": False, "mentions": [], "metadata": {"to_persona": target}}))
    said = await answers(chat, sent)
    print(*[f"[{m.sender}] {m.body[:600]}" for m in chat.get_messages()], sep="\n", flush=True)
    del changes, receiving
    os._exit(0 if any(expected in body for body in said) else 1)  # the open connection would keep the loop alive


asyncio.run(main())
