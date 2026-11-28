#!/usr/bin/env python3
"""Regenerate Sources/UsageCore/Resources/model-prices.json from LiteLLM's public price list.

The app estimates what local Claude and Codex usage would cost on the
pay-per-token API. LiteLLM's list is over 5 MB, so this keeps only chat models
for Claude, OpenAI (GPT, o-series, Codex), Gemini and Grok, and only the price
fields the app reads. Prices change rarely: run this by hand when a new model
ships, then review the diff.

The selection follows t3code's usagePricing.ts (MIT): a plain model name keeps
its own entry; otherwise the name after the last "/" of a provider entry is
used, with the model maker's own API beating clouds and resellers. Entries
that disagree on a price are dropped, so a model is unpriced rather than wrong.

Usage: python3 scripts/update-prices.py [--input FILE] [--output FILE]
"""
import argparse
from datetime import date
import json
from pathlib import Path
import re
import sys
import urllib.request

SOURCE = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUTPUT = ROOT / "Sources/UsageCore/Resources/model-prices.json"

FIRST_PARTY = {"anthropic", "deepseek", "gemini", "meta", "mistral", "openai", "xai"}
KEEP_NAME = re.compile(r"^(claude-|gpt-|o[1-9]|codex|gemini-|grok-)")
MODES = {"chat", "responses", "completion"}
PRICE_FIELD = re.compile(
    r"^(input_cost_per_token|output_cost_per_token|cache_read_input_token_cost"
    r"|cache_creation_input_token_cost|cache_creation_input_token_cost_above_1hr)"
    r"(_above_\d+k_tokens)?(_priority|_ultrafast)?$"
)


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def prices(entry):
    """The price fields the app uses, or None when the entry can't price a chat request."""
    if not isinstance(entry, dict) or entry.get("mode") not in MODES:
        return None
    kept = {key: value for key, value in entry.items() if PRICE_FIELD.match(key) and is_number(value)}
    if "input_cost_per_token" not in kept or "output_cost_per_token" not in kept:
        return None
    special = entry.get("provider_specific_entry")
    if isinstance(special, dict) and is_number(special.get("fast")):
        kept["fast_multiplier"] = special["fast"]
    return kept


def merge(candidates):
    """Combine entries that agree on every price they share; None if any price conflicts."""
    merged = {}
    for candidate in candidates:
        for key, value in candidate.items():
            if key in merged and merged[key] != value:
                return None
            merged[key] = value
    return merged


def build(document):
    plain = {}
    aliases = {}
    for raw_key, entry in document.items():
        entry_prices = prices(entry)
        if entry_prices is None:
            continue
        key = raw_key.strip().lower()
        if "/" in key:
            name = key.rsplit("/", 1)[1]
            group = "maker" if key.split("/", 1)[0] in FIRST_PARTY else "other"
        elif key.startswith("anthropic."):
            name, group = key[len("anthropic."):], "other"
        else:
            plain[key] = entry_prices
            continue
        aliases.setdefault(name, {"maker": [], "other": []})[group].append(entry_prices)

    table = dict(plain)
    for name, groups in aliases.items():
        if name in table:
            continue
        merged = merge(groups["maker"] or groups["other"])
        if merged is not None:
            table[name] = merged

    return {
        name: table[name]
        for name in sorted(table)
        if KEEP_NAME.match(name) and "@" not in name and ":" not in name
    }


def render(models, fetched):
    lines = [
        "{",
        f'  "source": {json.dumps(SOURCE)},',
        f'  "fetched": {json.dumps(fetched)},',
        '  "unit": "US dollars per token",',
        '  "models": {',
    ]
    rows = [f"    {json.dumps(name)}: {json.dumps(fields, sort_keys=True, separators=(',', ':'))}"
            for name, fields in models.items()]
    lines.append(",\n".join(rows))
    lines += ["  }", "}", ""]
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--input", type=Path, help="a saved copy of LiteLLM's price list (default: download it)")
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    if args.input:
        text = args.input.read_text()
    else:
        with urllib.request.urlopen(SOURCE, timeout=30) as response:
            text = response.read().decode()
    models = build(json.loads(text))
    if not models:
        sys.exit("No models matched. Has LiteLLM's format changed?")

    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(render(models, date.today().isoformat()))
    size = args.output.stat().st_size
    print(f"Wrote {len(models)} models ({size // 1024} KB) to {args.output}")


if __name__ == "__main__":
    main()
