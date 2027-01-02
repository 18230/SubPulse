"""Exercise the worker's JSON protocol without loading model weights."""
import io
import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import call, patch


class TranslationRequestTest(unittest.TestCase):
    def test_inline_and_standalone_languages(self):
        # Importing the CLI redirects stdout and sets offline flags.
        engine = str(Path(__file__).resolve().parents[1] / "engine")
        with patch.object(sys, "path", [engine, *sys.path]), patch.object(sys, "stdout"), patch.dict(os.environ):
            import asr_worker as worker

        langs = dict(target_lang="英语", source_lang="Chinese")
        requests = [
            dict(cmd="translate", text="原文", context="提示", **langs),
            dict(cmd="transcribe", pcm_b64="AAAAAA==", do_translate=True, mt_context="提示", **langs),
            dict(cmd="transcribe_file", path="fixture", do_translate=True, **langs),
            dict(cmd="transcribe_file", path="fixture", do_translate=True),
            dict(cmd="transcribe_file", path="fixture", do_translate=False),
        ]
        stream = io.StringIO("\n".join(map(json.dumps, requests)))
        with (patch.object(sys, "stdin", stream), patch.object(worker, "emit") as emit,
              patch.object(worker, "ASREngine") as asr, patch.object(worker, "MTEngine") as mt):
            asr.return_value.transcribe_pcm.return_value = {"text": "原文"}
            asr.return_value.transcribe_file.return_value = {"text": "原文"}
            mt.return_value.translate.return_value = ("translation", 1)
            worker.run_server()
            self.assertEqual(mt.return_value.translate.call_args_list, [
                call("原文", context="提示", **langs),
                call("原文", context="提示", **langs),
                call("原文", context="", **langs),
                call("原文", context="", target_lang="简体中文", source_lang=""),
            ])
            self.assertEqual([c.args[0]["event"] for c in emit.call_args_list],
                             ["ready", "translated", "result", "result", "result", "result"])
