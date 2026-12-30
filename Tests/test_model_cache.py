from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
import model_cache as cache


class CacheTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        mock = patch.object(cache, "HF_HUB_CACHE", str(root))
        mock.start()
        self.addCleanup(mock.stop)
        self.model = cache.MODELS[0]
        self.path = root / ("models--" + self.model.replace("/", "--")) / "snapshots" / ("1" * 40)
        self.path.mkdir(parents=True)
        for name in ("config.json", "tokenizer_config.json", "tokenizer.json", "model.safetensors"):
            (self.path / name).write_text("{}")

    def test_offline_hit(self):
        messages = []
        with patch.object(cache.subprocess, "run") as run:
            self.assertEqual(cache.resolve(self.model, messages.append, False), str(self.path))
            run.assert_not_called()
        self.assertEqual(len(messages), 1)
        self.assertIn("本地", messages[0])

    def test_missing_shard(self):
        (self.path / "model.safetensors.index.json").write_text('{"weight_map":{"a":"part.safetensors"}}')
        messages = []
        with patch.object(cache.subprocess, "run") as run:
            with self.assertRaises(RuntimeError):
                cache.resolve(self.model, messages.append, True)
            run.assert_not_called()
            run.side_effect = lambda *a, **kw: (self.path / "part.safetensors").write_text("data")
            cache.resolve(self.model, messages.append, False)
            run.assert_called_once()
        self.assertIn("下载", messages[0])
        self.assertIn("本地", messages[1])

    def test_download(self):
        with patch.object(cache, "snapshot_download") as fetch:
            cache.download(self.model)
            fetch.assert_not_called()
            weights = self.path / "model.safetensors"
            weights.unlink()
            fetch.side_effect = lambda *a, **kw: weights.write_text("data")
            cache.download(self.model)
            fetch.assert_called_once()
            with self.assertRaises(ValueError):
                cache.download("not/allowed")

    def test_delete(self):
        with self.assertRaises(ValueError):
            cache.remove(self.model, {self.model})
        with self.assertRaises(ValueError):
            cache.remove("other/model", set())
        self.assertTrue(self.path.exists())
        cache.remove(self.model, set())
        self.assertFalse(self.path.exists())


if __name__ == "__main__":
    unittest.main()
