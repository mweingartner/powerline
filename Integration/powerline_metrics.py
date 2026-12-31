"""Optional client-side reporting for Powerline on macOS. Standard library only."""
import json
import math
import os
from pathlib import Path
import stat
import time
import uuid


def report(server, model, tokens, seconds, *, finished=None):
    """Send a final result to each active consumer. Safe if Powerline is closed."""
    if server not in ("Ollama", "LM Studio", "Chatter") or not isinstance(model, str) or not model:
        return False
    if type(tokens) is not int or tokens <= 0 or type(seconds) not in (int, float):
        return False
    if not math.isfinite(seconds) or seconds <= 0:
        return False
    event = dict(server=server, model=model, tokens=tokens, seconds=seconds,
                 finished=finished if finished is not None else time.time())
    recorded = _send("Inference.pipe", event)
    displayed = _send("LiveInference.pipe", event)
    return recorded or displayed


def _send(name, event):
    line = json.dumps(event, separators=(",", ":")).encode() + b"\n"
    path = Path.home() / "Library/Application Support/Powerline" / name
    try:
        fd = os.open(path, os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        try:
            info = os.fstat(fd)
            if not stat.S_ISFIFO(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
                return False
            if len(line) > min(4096, os.fpathconf(fd, "PC_PIPE_BUF")):
                return False
            return os.write(fd, line) == len(line)
        finally:
            os.close(fd)
    except OSError:
        return False


def ollama(result):
    """Use the final /api/chat or /api/generate event, including a streamed final event."""
    elapsed = result.get("eval_duration")
    if type(elapsed) not in (float, int) or result.get("done") is not True:
        return False
    return report("Ollama", result.get("model"), result.get("eval_count"), elapsed / 1e9)


def lm_studio(result):
    """Use the result of /api/v1/chat, or the result object from its chat.end event."""
    stats = result.get("stats") or {}
    count = stats.get("total_output_tokens")
    rate = stats.get("tokens_per_second")
    if type(count) is not int or type(rate) not in (float, int) or rate <= 0:
        return False
    return report("LM Studio", result.get("model_instance_id"), count, count / rate)


class Stream:
    """Use one instance per request. Pass each decoded event to update(),
    or call advance() with actual output token counts. Only numeric progress
    and the model identity go to Powerline. The filter never buffers replies.
    """

    def __init__(self, server=None, model=None):
        self.server = server
        self.model = model
        self.stream = str(uuid.uuid4())
        self._count = 0
        self._approximate = False
        self._sent = None
        self._closed = False

    def _emit(self, ended):
        if self.server not in ("Ollama", "LM Studio", "Chatter") or not isinstance(self.model, str) or not self.model:
            return False
        return _send("LiveInference.pipe", dict(server=self.server, model=self.model, stream=self.stream,
                                               at=time.time(), count=self._count,
                                               approximate=self._approximate, ended=ended))

    def advance(self, tokens=1, *, approximate=False):
        """Report newly decoded tokens. Calls are coalesced to five per second."""
        if self._closed or type(tokens) is not int or tokens <= 0:
            return False
        self._count += tokens
        self._approximate |= approximate
        now = time.monotonic()
        if self._sent is not None and now - self._sent < 0.2:
            return False
        self._sent = now
        return self._emit(False)

    def close(self):
        if self._closed:
            return False
        self._closed = True
        return self._emit(True)

    def update(self, event):
        """Consume Ollama /api/chat or /api/generate, or LM Studio /api/v1/chat."""
        if not isinstance(event, dict) or self._closed:
            return False
        kind = event.get("type")
        if kind == "chat.start":
            self.server, self.model = "LM Studio", event.get("model_instance_id")
        elif kind == "chat.end" or "stats" in event and "model_instance_id" in event:
            self.close()
            return lm_studio(event.get("result", event))
        elif kind in ("message.delta", "reasoning.delta") and event.get("content"):
            return self.advance(approximate=True)
        elif kind == "error" or event.get("error"):
            return self.close()
        elif "done" in event or "eval_duration" in event:
            self.server = "Ollama"
            self.model = event.get("model") or self.model
            if event.get("done"):
                self.close()
                return ollama(event)
            message = event.get("message") or {}
            scores = event.get("logprobs") or message.get("logprobs")
            if isinstance(scores, list) and scores:
                return self.advance(len(scores))
            if event.get("response") or event.get("thinking") or message.get("content") or message.get("thinking"):
                return self.advance(approximate=True)
        return False


if __name__ == "__main__":
    # Transparent filter for NDJSON and single-line SSE data events.
    import sys
    stream = Stream()
    try:
        for raw in sys.stdin.buffer:
            sys.stdout.buffer.write(raw)
            sys.stdout.buffer.flush()
            try:
                obj = json.loads(raw.removeprefix(b"data:").strip())
                if stream._closed:
                    stream = Stream()
                stream.update(obj)
            except (ValueError, TypeError, AttributeError, OverflowError):
                pass
    finally:
        stream.close()
