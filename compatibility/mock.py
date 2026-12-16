"""Loopback-only, deterministic one-answer model. Never executes any tools."""
from contextlib import contextmanager
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Event, Thread
from time import time


PROMPT_TOKENS = 10
ANSWER_TOKENS = 1
TOTAL_TOKENS = PROMPT_TOKENS + ANSWER_TOKENS
RELEASE_TIMEOUT = 25
MESSAGE_ID = "msg_probe"


def completion(model):
    msg = {"role": "assistant", "content": "READY"}
    usage = {"prompt_tokens": PROMPT_TOKENS, "completion_tokens": ANSWER_TOKENS,
             "total_tokens": TOTAL_TOKENS}
    return {"id": "chatcmpl-123", "object": "chat.completion", "model": model,
            "created": int(time()), "usage": usage,
            "choices": [{"index": 0, "message": msg, "finish_reason": "stop"}]}


def responses(model):
    # Codex's Responses stream, including the terminal persisted assistant item.
    message = {"id": MESSAGE_ID, "type": "message", "role": "assistant",
               "status": "in_progress", "content": []}
    response = {"id": "resp_probe", "object": "response", "created_at": int(time()),
                "status": "in_progress", "output": [], "model": model}
    part = {"type": "output_text", "text": "READY", "annotations": []}
    yield {"type": "response.created", "response": response}
    yield {"type": "response.output_item.added", "output_index": 0, "item": message}
    yield {"type": "response.content_part.added", "output_index": 0, "content_index": 0,
           "item_id": MESSAGE_ID, "part": dict(part, text="")}
    yield {"type": "response.output_text.delta", "output_index": 0, "content_index": 0,
           "item_id": MESSAGE_ID, "delta": "READY"}
    yield {"type": "response.output_text.done", "output_index": 0, "content_index": 0,
           "item_id": MESSAGE_ID, "text": "READY"}
    yield {"type": "response.content_part.done", "output_index": 0, "content_index": 0,
           "item_id": MESSAGE_ID, "part": part}
    message = dict(message, status="completed", content=[part])
    yield {"type": "response.output_item.done", "output_index": 0, "item": message}
    yield {"type": "response.completed",
           "response": dict(response, status="completed", output=[message],
                            usage={"input_tokens": PROMPT_TOKENS, "output_tokens": ANSWER_TOKENS,
                                   "total_tokens": TOTAL_TOKENS})}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, data, *, stream=False):
        content = data.encode() if stream else json.dumps(data).encode()
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/event-stream" if stream else "application/json")
        self.send_header("Content-Length", str(len(content)))
        self.end_headers()
        self.wfile.write(content)

    def do_GET(self):
        self.reply({"object": "list", "data": [{"id": "probe", "object": "model",
                                                "created": 1, "owned_by": "swarmbell"}]})

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))) or "{}")
        model = payload.get("model", "probe")
        path = self.path.partition("?")[0]
        if path.endswith(":countTokens"):
            return self.reply({"totalTokens": PROMPT_TOKENS})
        self.server.started.set()
        self.server.release.wait(RELEASE_TIMEOUT)
        if path.endswith("/responses"):
            return self.reply("".join(
                f"event: {event['type']}\ndata: {json.dumps(dict(event, sequence_number=i))}\n\n"
                for i, event in enumerate(responses(model))), stream=True)
        if path.endswith((":streamGenerateContent", ":generateContent")):
            result = {"candidates": [{"content": {"parts": [{"text": "READY"}], "role": "model"},
                                      "finishReason": "STOP", "index": 0}],
                      "usageMetadata": {"promptTokenCount": PROMPT_TOKENS,
                                        "candidatesTokenCount": ANSWER_TOKENS,
                                        "totalTokenCount": TOTAL_TOKENS}}
            if path.endswith(":streamGenerateContent"):
                return self.reply(f"data: {json.dumps(result)}\n\n", stream=True)
            return self.reply(result)
        if not path.endswith("/chat/completions"):
            return self.send_error(HTTPStatus.NOT_FOUND, "Unsupported endpoint")
        chat = completion(model)
        if not payload.get("stream"):
            return self.reply(chat)
        chat["object"] = "chat.completion.chunk"
        choice = chat["choices"][0]
        choice["delta"] = choice.pop("message")
        choice["finish_reason"] = None
        start = json.dumps(chat)
        choice.update(delta={}, finish_reason="stop")
        self.reply(f"data: {start}\n\ndata: {json.dumps(chat)}\n\ndata: [DONE]\n\n", stream=True)


@contextmanager
def mock_model():
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.started = Event()
        server.release = Event()
        server.url = "http://127.0.0.1:" + str(server.server_port)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield server
        finally:
            server.release.set()
            server.shutdown()
