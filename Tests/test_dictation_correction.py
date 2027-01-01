"""Offline tests for the dictation scorer. No speech recordings or network needed."""
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
import mlx.core as mx
from tokenizers import Tokenizer, models
from mlx_lm.models.hunyuan_v1_dense import Model, ModelArgs
import dictation_correction as dc


class CorrectionTests(unittest.TestCase):
    def test_protected_inputs_do_not_run_inference(self):
        ranker = object.__new__(dc.Corrector)
        ranker.variants = set()
        for text in ("", "Open AI", "请保留 001234", "金额 19.90 元", "“我想用流失识别”",
                     "他叫李响。", "用 test_data", "https://example.com/你好", "长句" * 46):
            self.assertEqual(ranker.correct(text, time.monotonic() + 1), text)
        self.assertEqual(ranker.correct("时间流逝", time.monotonic() - 1), "时间流逝")
        for text, protected in (("发给李响", "李响"), ("陈晨老师", "陈晨"),
                                ("不不不", "不不不"), ("三月 5 日", "5")):
            start = text.index(protected)
            self.assertTrue(set(range(start, start + len(protected))) <= dc.protected_positions(text))

    def test_token_span_and_cache_fork(self):
        self.assertEqual(dc.token_span([0, 4, 2, 3], [0, 1, 3]), (1, 3, 2))
        cache = dc.PrefixCache()
        keys = mx.array([[[[1], [2], [3]]]])
        cache.update_and_fetch(keys, keys)
        cache.offset = 2
        tail = mx.array([[[[4]]], [[[5]]]])
        k, v = cache.update_and_fetch(tail, tail)
        self.assertEqual(k.reshape(2, 3).tolist(), [[1, 2, 4], [1, 2, 5]])
        self.assertEqual(v.tolist(), k.tolist())

    def test_prediction_uses_current_vocabulary(self):
        # A tiny HY model with distinct token IDs in each snapshot. No real weights.
        args = ModelArgs(model_type="hunyuan_v1_dense", vocab_size=12, hidden_size=32,
                         num_hidden_layers=1, intermediate_size=64, num_attention_heads=2,
                         num_key_value_heads=1, head_dim=16, rms_norm_eps=1e-5)
        model = Model(args)
        with tempfile.TemporaryDirectory() as tmp:
            for token_id in [4, 7]:
                vocab = {"测试": 0, "失": 1, "流失": 2, "流式": 3, "式": token_id}
                for i in range(4, token_id):
                    vocab[str(i)] = i
                tk = Tokenizer(models.WordLevel(vocab=vocab))
                tk.save(str(Path(tmp) / "tokenizer.json"))
                ranker = dc.Corrector(model, tmp)
                self.assertIn((token_id, "式"), ranker.singles["shi"])
                self.assertEqual(set(ranker.words[ranker.key("流失")]), {"流失", "流式"})
                self.assertIs(ranker.model, model)

    def test_ambiguous_or_weak_scores_are_rejected(self):
        ranker = object.__new__(dc.Corrector)
        ranker.variants = set()
        ranker.model = type("Stub", (), {"layers": []})()
        other = dc.Candidate("流式识别", [], 1, 2, 2, False, prior=4, gain=13, local=8)
        runner = dc.Candidate("流逝识别", [], 1, 2, 2, False, prior=3, gain=12, local=7)
        with patch.object(ranker, 'shortlist', return_value=[other, runner]):
            self.assertEqual(ranker.correct("流失识别", time.monotonic() + 1), "流失识别")
        with patch.object(ranker, 'shortlist', return_value=[other]):
            self.assertEqual(ranker.correct("流失识别", time.monotonic() + 1), "流式识别")
            other.gain = 4
            with patch.object(ranker, 'vote', return_value=-3):
                self.assertEqual(ranker.correct("流失识别", time.monotonic() + 1), "流失识别")

    def test_long_text_splits_by_punctuation_and_guards_quotes(self):
        ranker = object.__new__(dc.Corrector)
        ranker.variants = set()
        seen = []

        def fake_clause(clause, _deadline):
            seen.append(clause)
            return clause.replace("流失", "流式").replace("原马", "源码")

        text = (
            "今天先测试一下这个流失识别的稳定性，"
            "“这里面引号跨越逗号，原马不要改。”"
            "然后帮我看一下另外一个项目的原马在哪里，最后记得把今天的改动同步一下再继续验证整体流程效果是否符合预期，确保没有任何遗漏。"
        )
        self.assertGreater(len(text), 90)
        with patch.object(ranker, '_correct_clause', side_effect=fake_clause):
            out = ranker.correct(text, time.monotonic() + 3)
        self.assertIn("流式识别", out)
        self.assertIn("“这里面引号跨越逗号，原马不要改。”", out)
        self.assertIn("另外一个项目的源码在哪里", out)
        self.assertEqual(len(out), len(text))
        self.assertFalse(any("原马不要改" in c for c in seen))
        self.assertEqual(ranker.correct(text, time.monotonic() - 1), text)


if __name__ == "__main__":
    unittest.main()
