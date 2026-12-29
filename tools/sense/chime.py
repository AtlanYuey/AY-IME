#!/usr/bin/env python3
"""Turns one of Chime's small models into a file that llama.cpp reads, with 8 bits a weight.

    chime.py <folder with model.safetensors, vocab.json, config.json> <out.gguf> <name>

It is a Llama model without biases, whose vocabulary is a plain list of words: a text is split by
always taking the longest word. llama.cpp knows that way of splitting as "rwkv". Needs nothing but
Python, and gives the same bytes everywhere, so that the result can be checked too.
"""
import array
import json
import os
import struct
import sys

TEXT, LIST, U32, I32, F32 = 8, 9, 4, 5, 6   # types of values in a GGUF file
PLAIN, Q8 = 0, 8                            # types of tensors: 32-bit floats, blocks of 32 with 8 bits


def text(s):
    b = s.encode()
    return struct.pack("<Q", len(b)) + b


def value(kind, v):
    if kind == TEXT:
        return text(v)
    if kind == LIST:
        of, items = v
        return struct.pack("<IQ", of, len(items)) + b"".join(value(of, x) for x in items)
    return struct.pack({U32: "<I", I32: "<i", F32: "<f"}[kind], v)


def tensors(path):
    """The name, shape and numbers of everything in a safetensors file with 16-bit floats."""
    with open(path, "rb") as f:
        size, = struct.unpack("<Q", f.read(8))
        header = json.loads(f.read(size))
        for name, about in header.items():
            if name == "__metadata__":
                continue
            if about["dtype"] != "F16":
                raise SystemExit(f"{name} has numbers of the kind {about['dtype']}")
            start, end = about["data_offsets"]
            f.seek(8 + size + start)
            yield name, about["shape"], struct.unpack(f"<{(end - start) // 2}e", f.read(end - start))


def turned(numbers, rows, columns, heads):
    """llama.cpp wants the two halves of every head's rows one by one in turns."""
    each = rows // heads
    out = []
    for head in range(heads):
        for i in range(each // 2):
            for half in (0, each // 2):
                row = head * each + half + i
                out.extend(numbers[row * columns:(row + 1) * columns])
    return out


def packed(numbers):
    """Blocks of 32: a scale, then a byte for each number."""
    out = bytearray()
    for i in range(0, len(numbers), 32):
        block = numbers[i:i + 32]
        step = max(max(block), -min(block)) / 127
        out += struct.pack("<e", step)
        times = 1 / step if step else 0
        out += array.array("b", [int(x * times + (0.5 if x > 0 else -0.5)) for x in block]).tobytes()
    return bytes(out)


def main():
    folder, path, name = sys.argv[1:4]
    with open(os.path.join(folder, "config.json"), encoding="utf-8") as f:
        c = json.load(f)
    with open(os.path.join(folder, "vocab.json"), encoding="utf-8") as f:
        words = json.load(f)
    heads, pairs, layers = c["num_attention_heads"], c["num_key_value_heads"], c["num_hidden_layers"]
    if words[:2] != ["<|endoftext|>", "<unk>"] or len(words) != c["vocab_size"]:
        raise SystemExit("not the vocabulary that was expected")

    names = {"embed_tokens.weight": "token_embd.weight", "norm.weight": "output_norm.weight"}
    parts = {"input_layernorm": "attn_norm", "post_attention_layernorm": "ffn_norm", "self_attn.q_proj": "attn_q",
             "self_attn.k_proj": "attn_k", "self_attn.v_proj": "attn_v", "self_attn.o_proj": "attn_output",
             "mlp.gate_proj": "ffn_gate", "mlp.down_proj": "ffn_down", "mlp.up_proj": "ffn_up"}
    for i in range(layers):
        for theirs, ours in parts.items():
            names[f"layers.{i}.{theirs}.weight"] = f"blk.{i}.{ours}.weight"
    ready = {}
    for theirs, shape, numbers in tensors(os.path.join(folder, "model.safetensors")):
        ours = names.pop(theirs)   # stops here if there is anything unknown
        if ".attn_q." in ours:
            numbers = turned(numbers, *shape, heads)
        elif ".attn_k." in ours:
            numbers = turned(numbers, *shape, pairs)
        ready[ours] = (shape, PLAIN, struct.pack(f"<{len(numbers)}f", *numbers)) if len(shape) == 1 else (shape, Q8, packed(numbers))
    if names:
        raise SystemExit(f"missing: {', '.join(names)}")

    escaped = [w.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t") for w in words]
    about = [
        ("general.architecture", TEXT, "llama"), ("general.name", TEXT, name), ("general.file_type", U32, 7),
        ("general.quantization_version", U32, 2),
        ("llama.context_length", U32, c["max_position_embeddings"]), ("llama.embedding_length", U32, c["hidden_size"]),
        ("llama.block_count", U32, layers), ("llama.feed_forward_length", U32, c["intermediate_size"]),
        ("llama.attention.head_count", U32, heads), ("llama.attention.head_count_kv", U32, pairs),
        ("llama.attention.key_length", U32, c["head_dim"]), ("llama.attention.value_length", U32, c["head_dim"]),
        ("llama.rope.dimension_count", U32, c["head_dim"]), ("llama.rope.freq_base", F32, c["rope_theta"]),
        ("llama.attention.layer_norm_rms_epsilon", F32, c["rms_norm_eps"]), ("llama.vocab_size", U32, len(words)),
        ("tokenizer.ggml.model", TEXT, "rwkv"), ("tokenizer.ggml.tokens", LIST, (TEXT, escaped)),
        ("tokenizer.ggml.token_type", LIST, (I32, [3, 2] + [1] * (len(words) - 2))),
        ("tokenizer.ggml.bos_token_id", U32, 0), ("tokenizer.ggml.eos_token_id", U32, 0),
        ("tokenizer.ggml.unknown_token_id", U32, 1),
    ]
    head = b"GGUF" + struct.pack("<IQQ", 3, len(ready), len(about))
    head += b"".join(text(key) + struct.pack("<I", kind) + value(kind, v) for key, kind, v in about)
    at = 0
    for ours, (shape, kind, data) in ready.items():
        head += text(ours) + struct.pack(f"<I{len(shape)}QIQ", len(shape), *reversed(shape), kind, at)
        at += -(-len(data) // 32) * 32
    with open(path, "wb") as f:
        f.write(head.ljust(-(-len(head) // 32) * 32, b"\0"))
        for _, _, data in ready.values():
            f.write(data.ljust(-(-len(data) // 32) * 32, b"\0"))


if __name__ == "__main__":
    main()
