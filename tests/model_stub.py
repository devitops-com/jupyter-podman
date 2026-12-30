"""model_stub.py PORT KEY LOG: an OpenAI-compatible model server that plays one scene, for tests without a network. Asked
for the first time, it calls the Jupyter MCP tool that makes a notebook; once it has the tool's result, it says so in a
text. The notebook's name is the word after "named" in the user's message. And where that names a picture in /work, as
OpenWork does with one that is attached, it reads it with the agent's tool for files. Every chat request is a line of JSON in LOG."""
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT, KEY, LOG = int(sys.argv[1]), sys.argv[2], sys.argv[3]
MODELS = {"object": "list", "data": [{"id": "stub", "object": "model", "context_length": 65536,
                                      "architecture": {"input_modalities": ["text", "image"], "output_modalities": ["text"]}}]}
USAGE = {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}


def called(tool, arguments):
    call = {"index": 0, "id": f"call_{time.monotonic_ns()}", "type": "function", "function": {"name": tool, "arguments": json.dumps(arguments)}}
    return {"role": "assistant", "content": None, "tool_calls": [call]}


def scene(request):
    """The model's part: the next message, and why it ends."""
    messages, tools = request["messages"], [t["function"]["name"] for t in request.get("tools") or []]
    said = max((i for i, m in enumerate(messages) if m["role"] == "user"), default=0)
    picture = re.search(r'\\"(/work/[^"\\]+\.png)\\"', json.dumps(messages[said].get("content")))
    if picture and "read" in tools and not any(m["role"] == "tool" for m in messages[said:]):
        path = next(t for t in request["tools"] if t["function"]["name"] == "read")["function"]["parameters"]["required"][0]
        return called("read", {path: picture[1]}), "tool_calls"
    if any(m["role"] == "tool" for m in messages):
        return {"role": "assistant", "content": "The notebook is there."}, "stop"
    tool = next((t for t in tools if t.endswith("create_notebook")), None)
    asked = re.findall(r"named (\S+\.ipynb)", json.dumps([m["content"] for m in messages if m["role"] == "user"]))
    if not (tool and asked):
        return {"role": "assistant", "content": "No tool, or nothing to do."}, "stop"
    return called(tool, {"file_path": asked[-1]}), "tool_calls"


class Stub(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, status, body, kind="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def allowed(self):
        if self.headers.get("Authorization") == f"Bearer {KEY}":
            return True
        self.reply(401, b'{"error": {"message": "wrong key"}}')
        return False

    def do_GET(self):
        if self.allowed():
            self.reply(200, json.dumps(MODELS).encode())

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if not self.allowed():
            return
        with open(LOG, "a", encoding="utf-8") as log:
            log.write(json.dumps(request) + "\n")
        message, reason = scene(request)
        base = {"id": "chatcmpl-1", "created": 1, "model": "stub"}
        if not request.get("stream"):
            choice = {"index": 0, "message": message, "finish_reason": reason}
            self.reply(200, json.dumps(base | {"object": "chat.completion", "choices": [choice], "usage": USAGE}).encode())
            return
        base["object"] = "chat.completion.chunk"
        chunks = [base | {"choices": [{"index": 0, "delta": message, "finish_reason": None}]},
                  base | {"choices": [{"index": 0, "delta": {}, "finish_reason": reason}]},
                  base | {"choices": [], "usage": USAGE}]
        self.reply(200, ("".join(f"data: {json.dumps(c)}\n\n" for c in chunks) + "data: [DONE]\n\n").encode(), "text/event-stream")


ThreadingHTTPServer(("127.0.0.1", PORT), Stub).serve_forever()
