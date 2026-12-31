"""Run with python3 -B -m unittest discover -s Integration."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import powerline_metrics as metrics


class ReportingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        env = patch.dict(os.environ, HOME=tmp.name)
        env.start()
        self.addCleanup(env.stop)
        self.root = Path.home() / "Library/Application Support/Powerline"
        self.root.mkdir(parents=True)
        self.live = self.channel("LiveInference.pipe")
        self.recorded = self.channel("Inference.pipe")

    def channel(self, name):
        path = self.root / name
        os.mkfifo(path, 0o600)
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        return fd

    def events(self, fd):
        data = os.read(fd, 8192)
        self.assertNotIn(b"PRIVATE", data)
        return [json.loads(row) for row in data.splitlines()]

    def test_ollama(self):
        stream = metrics.Stream()
        with patch("time.monotonic", side_effect=[1, 1.01, 1.25]):
            for _ in range(3):
                stream.update(dict(model="local", done=False, message=dict(content="PRIVATE"),
                                   logprobs=[{"token": "PRIVATE"}, {"token": "PRIVATE"}]))
        self.assertTrue(stream.update(dict(model="local", done=True, eval_count=6, eval_duration=300000000)))
        first, second, end, last = self.events(self.live)
        self.assertEqual([first["count"], second["count"]], [2, 6])
        self.assertFalse(second["approximate"])
        self.assertTrue(end["ended"])
        self.assertEqual(last["seconds"], 0.3)
        self.assertEqual(self.events(self.recorded), [last])

    def test_lm_studio_filter(self):
        events = [dict(type="chat.start", model_instance_id="a"),
                  dict(type="reasoning.delta", content="PRIVATE"), dict(type="message.delta", content="PRIVATE"),
                  dict(type="chat.end", result=dict(model_instance_id="a", output=["PRIVATE"],
                                                    stats=dict(total_output_tokens=12, tokens_per_second=24)))]
        original = b"\n".join(b"data: " + json.dumps(e).encode() + b"\n" for e in events) + b"\ndata: [DONE]\n"
        passed = subprocess.run([sys.executable, "-B", metrics.__file__], input=original, capture_output=True, check=True)
        self.assertEqual(passed.stdout, original)
        self.assertEqual(passed.stderr, b"")
        rows = self.events(self.live)
        self.assertTrue(rows[0]["approximate"])
        self.assertEqual(rows[0]["model"], "a")
        self.assertEqual(rows[0]["server"], "LM Studio")
        self.assertTrue(rows[-2]["ended"])
        self.assertEqual(rows[-1]["seconds"], 0.5)
        self.assertEqual(self.events(self.recorded), [rows[-1]])

    def test_no_reader_and_nonpipe(self):
        path = self.root / "LiveInference.pipe"
        path.unlink()
        path.write_text("original")
        (self.root / "Inference.pipe").unlink()
        self.assertFalse(metrics.Stream("Ollama", "local").advance())
        self.assertFalse(metrics.report("Ollama", "local", 10, 0.2))
        self.assertEqual(path.read_text(), "original")

    def test_abort_does_not_create_a_completed_run(self):
        stream = metrics.Stream("Ollama", "local")
        self.assertTrue(stream.update(dict(model="local", done=False, response="PRIVATE")))
        stream.close()
        stream.close()
        a, b = self.events(self.live)
        self.assertTrue(a["approximate"])
        self.assertTrue(b["ended"])
        self.assertEqual(self.events(self.recorded), [])
