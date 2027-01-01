#!/usr/bin/env python3
"""
SubPulse local MLX ASR + Translation (Tencent HY-MT) worker.

Communicates over stdin/stdout using newline-delimited JSON (JSONL).
All diagnostic / tqdm / HuggingFace logs are redirected to stderr so stdout
remains strictly valid JSONL.
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import json
import os
import re
import sys
import time
from typing import Optional

# Keep the inference process offline, including all tokenizer and model imports.
OFFLINE = any(os.environ.get(key, "").upper() in {"1", "TRUE", "YES", "ON"}
              for key in ("HF_HUB_OFFLINE", "TRANSFORMERS_OFFLINE"))
os.environ["HF_HUB_OFFLINE"] = os.environ["TRANSFORMERS_OFFLINE"] = "1"
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model_cache
import numpy as np

os.environ.setdefault("TOKENIZERS_PARALLELISM", "false")
os.environ.setdefault("HF_HUB_DISABLE_PROGRESS_BARS", "1")

# Real protocol stdout handle (redirect sys.stdout to stderr while running libraries)
PROTO_OUT = sys.stdout
sys.stdout = sys.stderr

SAMPLE_RATE = 16000
DEFAULT_ASR_MODEL = "mlx-community/Qwen3-ASR-0.6B-4bit"
DEFAULT_MT_MODEL = "mlx-community/Hy-MT2-1.8B-4bit"

SILENCE_HALLUCINATION_RE = re.compile(
    r"^(?:thank you for watching|thanks for watching|please subscribe|"
    r"subtitles by.*|amara\.org|谢谢观看|感谢观看|请订阅|字幕组.*|\.+|,+|\s*)$",
    re.IGNORECASE,
)

LANGUAGE_MAP = {
    "auto": None,
    "": None,
    "en": "English",
    "english": "English",
    "ja": "Japanese",
    "japanese": "Japanese",
    "ko": "Korean",
    "korean": "Korean",
    "zh": "Chinese",
    "chinese": "Chinese",
    "yue": "Cantonese",
    "cantonese": "Cantonese",
    "fr": "French",
    "de": "German",
    "es": "Spanish",
    "ru": "Russian",
}


def emit(payload: dict) -> None:
    PROTO_OUT.write(json.dumps(payload, ensure_ascii=False) + "\n")
    PROTO_OUT.flush()


def normalize_language(lang: Optional[str]) -> Optional[str]:
    if not lang:
        return None
    key = lang.strip().lower()
    if key in LANGUAGE_MAP:
        return LANGUAGE_MAP[key]
    return lang.strip()


def clean_text(text: str) -> str:
    text = (text or "").strip()
    if not text:
        return ""
    if SILENCE_HALLUCINATION_RE.match(text):
        return ""
    return text


def is_mostly_chinese(text: str) -> bool:
    if any("ぁ" <= ch <= "ヿ" or "가" <= ch <= "힣" for ch in text):
        return False
    chars = [c for c in text if not c.isspace() and c not in ".,!?;:'\"()-，。！？；：（）"]
    if not chars:
        return False
    cjk = sum(1 for c in chars if "\u4e00" <= c <= "\u9fff")
    return (cjk / len(chars)) >= 0.50


TARGET_TO_SOURCE_MAP = {
    "简体中文": "chinese",
    "繁体中文": None,
    "英语": "english",
    "日语": "japanese",
    "韩语": "korean",
    "法语": "french",
    "德语": "german",
    "西班牙语": "spanish",
    "葡萄牙语": "portuguese",
    "俄语": "russian",
    "意大利语": "italian",
    "阿拉伯语": "arabic",
    "土耳其语": "turkish",
    "泰语": "thai",
    "越南语": "vietnamese",
    "马来语": "malay",
    "印尼语": "indonesian",
    "菲律宾语": "filipino",
    "印地语": "hindi",
    "波兰语": "polish",
    "捷克语": "czech",
    "荷兰语": "dutch",
    "乌克兰语": "ukrainian",
    "波斯语": "persian",
    "希伯来语": "hebrew",
    "高棉语": "khmer",
    "缅甸语": "burmese",
    "孟加拉语": "bengali",
    "泰米尔语": "tamil",
    "泰卢固语": "telugu",
    "马拉地语": "marathi",
    "乌尔都语": "urdu",
    "古吉拉特语": "gujarati",
    "粤语": "cantonese",
}


def canonical_source_language(lang: Optional[str]) -> Optional[str]:
    key = (lang or "").strip().lower()
    if not key or key == "auto":
        return None
    if key in ("zh", "zh-cn", "zh-hans", "chinese", "mandarin", "中文", "简体中文"):
        return "chinese"
    if key in ("yue", "cantonese", "粤语", "粵語"):
        return "cantonese"
    if key in ("en", "english", "英语"):
        return "english"
    if key in ("ja", "jp", "japanese", "日语"):
        return "japanese"
    if key in ("ko", "kr", "korean", "韩语"):
        return "korean"
    if key in ("tl", "fil", "filipino", "tagalog", "菲律宾语"):
        return "filipino"
    if key in ("fa", "persian", "farsi", "波斯语"):
        return "persian"
    if key in ("he", "iw", "hebrew", "希伯来语"):
        return "hebrew"
    return key


def should_skip_translation(text: str, source_lang: Optional[str], target_lang: str) -> bool:
    target = (target_lang or "简体中文").strip()
    if target not in TARGET_TO_SOURCE_MAP:
        return False
    target_canonical = TARGET_TO_SOURCE_MAP[target]
    if target_canonical is None:
        return False
    src_canonical = canonical_source_language(source_lang)
    if src_canonical is not None:
        return src_canonical == target_canonical
    return target == "简体中文" and is_mostly_chinese(text)


class ASREngine:
    def __init__(self) -> None:
        self.session = None
        self.model_id: Optional[str] = None

    def load(self, model_id: str) -> float:
        model_id = (model_id or DEFAULT_ASR_MODEL).strip()
        if self.session is not None and self.model_id == model_id:
            return 0.0

        def notify(message):
            emit({"event": "loading", "kind": "asr", "model": model_id, "message": message})

        path = model_cache.resolve(model_id, notify, OFFLINE)
        t0 = time.perf_counter()

        from mlx_qwen3_asr import Session

        with contextlib.redirect_stdout(sys.stderr):
            session = Session(model=path)
            dummy = np.zeros(int(SAMPLE_RATE * 0.5), dtype=np.float32)
            try:
                session.transcribe(dummy, max_new_tokens=16)
            except Exception as exc:  # pragma: no cover
                print(f"[asr warmup warning] {exc}", file=sys.stderr, flush=True)

        self.session = session
        self.model_id = model_id
        elapsed = time.perf_counter() - t0
        emit(
            {
                "event": "loaded",
                "kind": "asr",
                "model": model_id,
                "elapsed_sec": round(elapsed, 2),
            }
        )
        return elapsed

    def transcribe_pcm(
        self,
        pcm: np.ndarray,
        *,
        language: Optional[str] = None,
        context: str = "",
        is_final: bool = True,
    ) -> dict:
        if self.session is None:
            raise RuntimeError("语音模型尚未加载")

        if pcm.size < int(SAMPLE_RATE * 0.15):
            return {"text": "", "language": "", "elapsed_ms": 0, "audio_sec": 0.0}

        rms = float(np.sqrt(np.mean(np.square(pcm))))
        if rms < 0.0025:
            return {
                "text": "",
                "language": "",
                "elapsed_ms": 0,
                "audio_sec": round(pcm.size / SAMPLE_RATE, 2),
            }

        peak = float(np.max(np.abs(pcm)))
        if 0.01 < peak < 0.25:
            gain = min(0.5 / peak, 6.0)
            pcm = np.clip(pcm * gain, -1.0, 1.0)

        audio_sec = pcm.size / SAMPLE_RATE
        lang = normalize_language(language)
        max_tokens = 256 if is_final else 64
        t0 = time.perf_counter()

        with contextlib.redirect_stdout(sys.stderr):
            res = self.session.transcribe(
                pcm,
                context=(context or "").strip(),
                language=lang,
                max_new_tokens=max_tokens,
            )

        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        return {
            "text": clean_text(getattr(res, "text", "")),
            "language": (getattr(res, "language", "") or "").strip(),
            "elapsed_ms": elapsed_ms,
            "audio_sec": round(audio_sec, 2),
        }

    def transcribe_file(
        self,
        path: str,
        *,
        language: Optional[str] = None,
        context: str = "",
    ) -> dict:
        if self.session is None:
            raise RuntimeError("语音模型尚未加载")

        lang = normalize_language(language)
        t0 = time.perf_counter()
        with contextlib.redirect_stdout(sys.stderr):
            res = self.session.transcribe(
                path,
                context=(context or "").strip(),
                language=lang,
            )
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        return {
            "text": clean_text(getattr(res, "text", "")),
            "language": (getattr(res, "language", "") or "").strip(),
            "elapsed_ms": elapsed_ms,
            "audio_sec": 0.0,
        }


class MTEngine:
    def __init__(self) -> None:
        self.model = None
        self.tokenizer = None
        self.sampler = None
        self.model_id: Optional[str] = None
        self.corrector = None
        self.model_path = None

    def load(self, model_id: str) -> float:
        model_id = (model_id or DEFAULT_MT_MODEL).strip()
        if self.model is not None and self.model_id == model_id:
            return 0.0

        def notify(message):
            emit({"event": "loading", "kind": "mt", "model": model_id, "message": message})

        path = model_cache.resolve(model_id, notify, OFFLINE)
        t0 = time.perf_counter()

        import mlx_lm
        from mlx_lm.sample_utils import make_sampler

        with contextlib.redirect_stdout(sys.stderr):
            model, tokenizer = mlx_lm.load(path)
            sampler = make_sampler(temp=0.0)
            # Short warm-up so Metal kernels compile before real subtitles arrive
            try:
                wp = "将以下文本翻译为简体中文，注意只需要输出翻译后的结果，不要额外解释：\n\nHello."
                if getattr(tokenizer, "chat_template", None):
                    wp = tokenizer.apply_chat_template(
                        [{"role": "user", "content": wp}],
                        tokenize=False,
                        add_generation_prompt=True,
                    )
                mlx_lm.generate(model, tokenizer, prompt=wp, max_tokens=12, sampler=sampler, verbose=False)
            except Exception as exc:  # pragma: no cover
                print(f"[mt warmup warning] {exc}", file=sys.stderr, flush=True)

        self.model = model
        self.tokenizer = tokenizer
        self.sampler = sampler
        self.corrector = None
        self.model_path = path
        self.model_id = model_id
        elapsed = time.perf_counter() - t0
        emit(
            {
                "event": "loaded",
                "kind": "mt",
                "model": model_id,
                "elapsed_sec": round(elapsed, 2),
            }
        )
        return elapsed

    def prepare_dictation(self):
        if self.model is None or self.corrector is not None:
            return
        from dictation_correction import Corrector
        ranker = Corrector(self.model, self.model_path)
        ranker.correct("这是一次音频测式。", time.monotonic() + 3)
        self.corrector = ranker

    def correct_dictation(self, text, model_id, expires):
        remaining = min(3.0, expires - time.time())
        if remaining <= 0 or self.corrector is None or model_id != self.model_id:
            return text
        return self.corrector.correct(text, time.monotonic() + remaining)

    def translate(self, text: str, context: str = "", target_lang: str = "简体中文", source_lang: str = "") -> tuple[str, int]:
        cleaned = (text or "").strip()
        if not cleaned:
            return "", 0
        target = (target_lang or "简体中文").strip() or "简体中文"
        if should_skip_translation(cleaned, source_lang, target):
            return cleaned, 0
        if self.model is None or self.tokenizer is None:
            raise RuntimeError("本地翻译模型尚未加载")

        # 1.8B models frequently leak or repeat previous sentences when given
        # context prompts. Always translate standalone on 1.8B for clean subtitles.
        use_context = bool(context and context.strip()) and ("7B" in (self.model_id or ""))
        if use_context:
            user_prompt = (
                f"{context.strip()}\n参考上面的信息，把下面的文本翻译为{target}，"
                f"注意不需要翻译上文，也不要额外解释：\n\n{cleaned}"
            )
        else:
            user_prompt = f"将以下文本翻译为{target}，注意只需要输出翻译后的结果，不要额外解释：\n\n{cleaned}"

        if getattr(self.tokenizer, "chat_template", None):
            prompt = self.tokenizer.apply_chat_template(
                [{"role": "user", "content": user_prompt}],
                tokenize=False,
                add_generation_prompt=True,
            )
        else:
            prompt = user_prompt

        import mlx_lm

        t0 = time.perf_counter()
        with contextlib.redirect_stdout(sys.stderr):
            out = mlx_lm.generate(
                self.model,
                self.tokenizer,
                prompt=prompt,
                max_tokens=128,
                sampler=self.sampler,
                verbose=False,
            )
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        translated = (out or "").strip()
        # Strip accidental multiline commentary or wrapping quotes
        if "\n" in translated:
            translated = translated.splitlines()[0].strip()
        translated = translated.strip('"').strip("“”").strip()
        # Let the caller decide whether falling back to the source is safe.
        return translated, elapsed_ms


def run_server() -> None:
    asr = ASREngine()
    mt = MTEngine()
    emit({"event": "ready", "default_model": DEFAULT_ASR_MODEL, "default_mt_model": DEFAULT_MT_MODEL})

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue

        seq = None
        try:
            req = json.loads(raw)
            cmd = req.get("cmd", "")
            seq = req.get("seq")

            if cmd == "ping":
                emit({"event": "pong", "loaded_model": asr.model_id, "loaded_mt_model": mt.model_id})
            elif cmd == "cache":
                try:
                    if req.get("remove"):
                        model_cache.remove(req["remove"], {asr.model_id, mt.model_id, *req["selected"]})
                    emit({"event": "cache", "items": model_cache.inventory()})
                except Exception as exc:
                    emit({"event": "cache", "error": str(exc)})
            elif cmd == "load":
                asr.load(req.get("model") or DEFAULT_ASR_MODEL)
            elif cmd == "load_mt":
                mt.load(req.get("model") or DEFAULT_MT_MODEL)
            elif cmd == "prepare_dictation":
                try:
                    mt.prepare_dictation()
                except Exception as exc:
                    print(f"[dictation unavailable] {type(exc).__name__}", file=sys.stderr, flush=True)
                emit({"event": "dictation_ready", "model": mt.model_id, "ready": mt.corrector is not None})
            elif cmd == "correct_dictation":
                text = req.get("text", "")
                try:
                    text = mt.correct_dictation(text, req.get("model"), req.get("expires", 0))
                except Exception as exc:
                    print(f"[dictation fallback] {type(exc).__name__}", file=sys.stderr, flush=True)
                emit({"event": "corrected", "id": req.get("id"), "text": text})
            elif cmd == "translate":
                text = req.get("text", "")
                ctx = req.get("context", "")
                target_lang = req.get("target_lang") or "简体中文"
                source_lang = req.get("source_lang") or ""
                translated, mt_ms = mt.translate(text, context=ctx, target_lang=target_lang, source_lang=source_lang)
                emit({"event": "translated", "seq": seq, "text": text, "translated": translated, "mt_elapsed_ms": mt_ms})
            elif cmd == "transcribe":
                b64 = req.get("pcm_b64", "")
                if not b64:
                    continue
                pcm = np.frombuffer(base64.b64decode(b64), dtype=np.float32).copy()
                out = asr.transcribe_pcm(
                    pcm,
                    language=req.get("language"),
                    context=req.get("context", ""),
                    is_final=bool(req.get("is_final", True)),
                )
                translated = ""
                mt_ms = 0
                if req.get("do_translate") and out["text"] and mt.model is not None:
                    translated, mt_ms = mt.translate(
                        out["text"],
                        context=req.get("mt_context", ""),
                    )
                emit(
                    {
                        "event": "result",
                        "seq": seq,
                        "is_final": bool(req.get("is_final", True)),
                        "utterance_id": req.get("utterance_id"),
                        "translated": translated,
                        "mt_elapsed_ms": mt_ms,
                        **out,
                    }
                )
            elif cmd == "transcribe_file":
                path = req.get("path", "")
                out = asr.transcribe_file(
                    path,
                    language=req.get("language"),
                    context=req.get("context", ""),
                )
                translated = ""
                mt_ms = 0
                if req.get("do_translate") and out["text"] and mt.model is not None:
                    translated, mt_ms = mt.translate(
                        out["text"],
                        context=req.get("mt_context", ""),
                    )
                emit(
                    {
                        "event": "result",
                        "seq": seq,
                        "is_final": True,
                        "utterance_id": req.get("utterance_id"),
                        "translated": translated,
                        "mt_elapsed_ms": mt_ms,
                        **out,
                    }
                )
            elif cmd == "quit":
                emit({"event": "bye"})
                break
            else:
                emit({"event": "error", "seq": seq, "message": f"未知指令: {cmd}"})
        except Exception as exc:
            emit({"event": "error", "seq": seq, "message": str(exc)})


def main() -> None:
    parser = argparse.ArgumentParser(description="SubPulse local MLX ASR + MT worker")
    parser.add_argument("--test-file", help="Run a single file transcription (+ optional MT) test and exit")
    parser.add_argument("--model", default=DEFAULT_ASR_MODEL, help="HF repo id for MLX Qwen3-ASR")
    parser.add_argument("--mt-model", default="", help="Optional HF repo id for MLX Hy-MT")
    parser.add_argument("--language", default="auto", help="Source language hint")
    parser.add_argument("--context", default="", help="Optional context string")
    args = parser.parse_args()

    if args.test_file:
        asr = ASREngine()
        asr.load(args.model)
        out = asr.transcribe_file(args.test_file, language=args.language, context=args.context)
        translated = ""
        mt_ms = 0
        if args.mt_model:
            mt = MTEngine()
            mt.load(args.mt_model)
            translated, mt_ms = mt.translate(out["text"])
        emit({"event": "result", "translated": translated, "mt_elapsed_ms": mt_ms, **out})
        return

    run_server()


if __name__ == "__main__":
    main()
