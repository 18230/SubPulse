"""Conservative Mandarin correction on the already loaded local HY-MT model.

Only explicit dictation requests enter here. All caches containing user text
are local to one request. Scores are log likelihood differences, not calibrated
probabilities. Uncertain, expensive or unsupported inputs keep their source.
"""
from collections import defaultdict
from dataclasses import dataclass
from pathlib import Path
import re
import time

import mlx.core as mx
from mlx_lm.models.cache import KVCache
from tokenizers import Tokenizer


PREFIX = "。原文："
PROTECTED = re.compile(
    r'\d[.:/-]\d|\d{4,}|[“”「」"《》‘’@/_`]|--|名叫|名字|我叫|他叫|她叫|人名|地名|姓氏|'
    r'姓[一-鿿]|朋友叫|拼音|书名|别改|原样|不要改成|写作|读作|叫做'
)
BEFORE_NAME = re.compile(r'发给|交给|联系|见到|遇到|通知|叫|署名|转给|转告|喊|找一下|收件人|同事|朋友|小区|住在|老家在|快递给|问问|告诉')
AFTER_NAME = re.compile(r'先生|女士|经理|老师|同学|主任|医生|教授|师傅|律师')
SENSITIVE = set("零一二三四五六七八九十百千万亿两〇不没别无非未勿")
HAN = re.compile('[一-鿿]')
CLAUSE_SPLIT = re.compile(r'([^。！？；，,!?;\n”」』》]+[。！？；，,!?;\n”」』》]*|[。！？；，,!?;\n”」』》]+)')
QUOTE_OPEN = {'“': '”', '「': '」', '『': '』', '《': '》'}
QUOTE_CLOSE = set(QUOTE_OPEN.values())


def split_clauses(text):
    return [m.group(0) for m in CLAUSE_SPLIT.finditer(text)]


def protected_positions(text):
    indices = set()
    for match in re.finditer(r'([一-鿿]{1,4})\1+', text):
        indices.update(range(*match.span()))
    for match in re.finditer(r'\d+', text):
        indices.update(range(match.start() - 1, match.end() + 1))
    for match in BEFORE_NAME.finditer(text):
        indices.update(range(match.end(), match.end() + 3))
    for match in AFTER_NAME.finditer(text):
        indices.update(range(match.start() - 3, match.end()))
    return indices


class PrefixCache(KVCache):
    """Keep the original pass, then fork just its common prefix for one batch."""
    def update_and_fetch(self, keys, values):
        def extend(old, new):
            if old is None:
                return new
            prefix = old[:, :, :self.offset, :]
            if new.shape[0] > 1:
                prefix = mx.broadcast_to(prefix, (new.shape[0], *prefix.shape[1:]))
            return mx.concatenate([prefix, new], axis=2)

        self.keys = extend(self.keys, keys)
        self.values = extend(self.values, values)
        self.offset += keys.shape[2]
        return self.keys, self.values


@dataclass
class Candidate:
    text: str
    ids: list[int]
    start: int
    old_end: int
    end: int
    near: bool
    prior: float = 0
    gain: float = 0
    local: float = 0


def token_span(old, new):
    # A character edit can change both the preceding and following BPE boundaries.
    i, a, b = 1, len(old), len(new)
    while i < min(a, b) and old[i] == new[i]:
        i += 1
    while min(a, b) > i and old[a - 1] == new[b - 1]:
        a -= 1
        b -= 1
    return i, a, b


class Corrector:
    def __init__(self, model, path):
        self.model = model
        self.tokenizer = Tokenizer.from_file(str(Path(path) / 'tokenizer.json'))
        table = Path(__file__).with_name('dictation_sounds.txt')
        if not table.exists():
            table = table.parent.parent / '.build' / table.name
        self.sounds, self.variants = {}, set()
        for line in table.read_text(encoding='utf-8').splitlines():
            char, sound, variant = line.split()
            self.sounds[char] = sound
            if variant == '1':
                self.variants.add(char)
        self.words = defaultdict(list)
        self.singles = defaultdict(list)
        # Never borrow a vocabulary or token ID from another model/quantization.
        for i in range(min(model.args.vocab_size, self.tokenizer.get_vocab_size())):
            word = self.tokenizer.decode([i])
            if not 1 <= len(word) <= 4 or not all(c in self.sounds for c in word):
                continue
            if self.variants.intersection(word):
                continue
            if len(word) == 1:
                self.singles[self.sounds[word]].append((i, word))
            else:
                self.words[self.key(word)].append(word)

    def key(self, word):
        return tuple(re.sub(r'^([zcs])h', r'\1', self.sounds[c]) for c in word)

    def encode(self, text):
        return self.tokenizer.encode(text, add_special_tokens=False)

    def alternatives(self, text, blocked, ids):
        seen = set()
        for pos in range(len(text)):
            for length in (2, 3, 4):
                source = text[pos:pos + length]
                if len(source) != length or not all(c in self.sounds for c in source):
                    continue
                for word in self.words.get(self.key(source), ()):
                    edits = [pos + i for i, (u, v) in enumerate(zip(source, word)) if u != v]
                    if not edits or edits[-1] - edits[0] > 1 or blocked.intersection(edits):
                        continue
                    other = text[:pos] + word + text[pos + length:]
                    if other in seen:
                        continue
                    seen.add(other)
                    tokens = self.encode(PREFIX + other).ids
                    k, a, b = token_span(ids, tokens)
                    if k < min(a, b) and b - k <= 2:
                        near = any(self.sounds[u] != self.sounds[v] for u, v in zip(source, word))
                        yield Candidate(other, tokens, k, a, b, near)

    def shortlist(self, text, cache, deadline):
        encoded = self.encode(PREFIX + text)
        ids = encoded.ids
        if len(ids) > 96:
            return []
        blocked = protected_positions(text)
        words = list(self.alternatives(text, blocked, ids))
        singles = []
        for j, (u, v) in enumerate(encoded.offsets):
            pos = u - len(PREFIX)
            if pos < 0 or v - u != 1 or pos in blocked:
                continue
            char = text[pos]
            if char not in self.sounds or self.tokenizer.decode([ids[j]]) != char:
                continue
            for token, word in self.singles.get(self.sounds[char], ()):
                if char != word:
                    singles.append((j, pos, token, word))

        # Read scores for all candidate starts from one pass over the source.
        indices = [(c.start - 1, c.ids[c.start]) for c in words]
        indices.extend((j - 1, token) for j, _, token, _ in singles)
        if not indices or time.monotonic() >= deadline:
            return []
        indices.extend(enumerate(ids[1:]))
        rows, cols = zip(*indices)
        logits = self.model(mx.array([ids[:-1]]), cache=cache)[0].astype(mx.float32)
        lp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
        scores = lp[mx.array(rows), mx.array(cols)].tolist()
        base = scores[len(words) + len(singles):]
        options = list(zip(words, scores))
        for (j, pos, _, word), score in zip(singles, scores[len(words):]):
            if score < -7 or score - base[j - 1] < 1:
                continue
            other = text[:pos] + word + text[pos + 1:]
            tokens = self.encode(PREFIX + other).ids
            if token_span(ids, tokens) == (j, j + 1, j + 1):
                options.append((Candidate(other, tokens, j, j + 1, j + 1, False), score))

        ranked = {}
        for c, score in options:
            # Penalize guesses that would require additional tokens or fuzzy sounds.
            gain = score - sum(base[c.start - 1:c.old_end - 1]) - 7 * (c.end - c.start - 1)
            if score < -18 or gain < -1 or (c.near and score < -6):
                continue
            edits = [i for i, (u, v) in enumerate(zip(text, c.text)) if u != v]
            if any(text[i] in SENSITIVE or c.text[i] in SENSITIVE for i in edits):
                continue
            # Don't copy a similar word from another part of the same sentence.
            if any(c.text[i:i + 2] in text for i in range(max(0, edits[-1] - 1), min(len(text) - 1, edits[0] + 1))):
                continue
            c.prior = gain - 1.5 * (c.old_end - c.start - 1) - 2 * int(c.near)
            if c.prior >= 0.5:
                ranked[c.text] = c
        if not ranked or time.monotonic() >= deadline:
            return []
        top = sorted(ranked.values(), key=lambda c: -c.prior)[:3]
        top = [c for c in top if c.prior >= top[0].prior - 3]
        if len(top) > 1 and len(ids) > 16 and top[0].prior > 8 and top[0].prior - top[1].prior > 2:
            top = top[:1]
        self.rescore(top, base, cache)
        return sorted(top, key=lambda c: -c.gain)

    def rescore(self, candidates, base, cache):
        size = max(len(c.ids) for c in candidates)
        tokens = mx.array([c.ids + [0] * (size - len(c.ids)) for c in candidates])
        offset = min(c.start for c in candidates) - 1
        for layer in cache:
            layer.offset = offset
        logits = self.model(tokens[:, offset:-1], cache=cache).astype(mx.float32)
        scores = mx.take_along_axis(logits, tokens[:, offset + 1:, None], axis=-1).squeeze(-1)
        scores = scores - mx.logsumexp(logits, axis=-1)
        for c, row in zip(candidates, scores.tolist()):
            row = [0] * offset + row
            start = c.start - 1
            c.gain = sum(row[start:len(c.ids) - 1]) - sum(base[start:])
            c.local = sum(row[start:c.end + 1]) - sum(base[start:c.old_end + 1])

    def vote(self, text, other):
        changed = [i for i, (u, v) in enumerate(zip(text, other)) if u != v]
        masked = '。' + text[:changed[0]] + '…' + text[changed[-1] + 1:] + '\n原句：'
        a, b = (self.encode(masked + t).ids for t in (text, other))
        k = next(i for i, (x, y) in enumerate(zip(a, b)) if x != y)
        # Use the model's own output projection, including untied heads.
        logits = self.model(mx.array([a[:k]]))[0, -1].astype(mx.float32)
        return (logits[b[k]] - logits[a[k]]).item()

    def _correct_clause(self, text, deadline):
        if (not 1 < len(text) <= 90 or not HAN.search(text) or PROTECTED.search(text)
                or self.variants.intersection(text) or time.monotonic() >= deadline):
            return text
        top = self.shortlist(text, [PrefixCache() for _ in self.model.layers], deadline)
        if not top or time.monotonic() >= deadline:
            return text
        best = top[0]
        gap = best.gain - (top[1].gain if len(top) > 1 else 0)
        if best.gain < 2.5 or gap < 2 or best.local < 1 or (best.near and best.gain < 15):
            return text
        if best.gain >= 9 and (best.prior >= 2 or best.gain >= 12):
            return best.text
        if best.gain < 9 and (best.prior < 2 or gap < min(best.gain, 4) or best.local < 2.5):
            return text
        if len(text) <= 32 and self.vote(text, best.text) >= 5 and time.monotonic() < deadline:
            return best.text
        return text

    def correct(self, text, deadline):
        if time.monotonic() >= deadline:
            return text
        if len(text) <= 90:
            return self._correct_clause(text, deadline)
        clauses = split_clauses(text)
        if len(clauses) <= 1:
            return text
        out = []
        quote_stack = []
        ascii_quote = False
        for clause in clauses:
            inside_quote = bool(quote_stack) or ascii_quote
            for ch in clause:
                if ch in QUOTE_OPEN:
                    quote_stack.append(QUOTE_OPEN[ch])
                elif ch in QUOTE_CLOSE and quote_stack and quote_stack[-1] == ch:
                    quote_stack.pop()
                elif ch == '"':
                    ascii_quote = not ascii_quote
            if inside_quote or time.monotonic() >= deadline or len(clause) > 90:
                out.append(clause)
            else:
                out.append(self._correct_clause(clause, deadline))
        return "".join(out)
