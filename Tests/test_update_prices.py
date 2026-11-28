"""Check how the price-table script picks models and prices."""
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("update_prices", ROOT / "scripts/update-prices.py")
update_prices = importlib.util.module_from_spec(spec)
spec.loader.exec_module(update_prices)


def chat(input_cost, output_cost, **extra):
    return {"mode": "chat", "input_cost_per_token": input_cost, "output_cost_per_token": output_cost, **extra}


class BuildTests(unittest.TestCase):
    def test_plain_name_beats_provider_entries(self):
        models = update_prices.build({
            "claude-test-1": chat(1e-6, 5e-6),
            "vertex_ai/claude-test-1": chat(9e-6, 9e-6),
        })
        self.assertEqual(models["claude-test-1"]["input_cost_per_token"], 1e-6)

    def test_model_maker_beats_reseller(self):
        models = update_prices.build({
            "openrouter/openai/gpt-test": chat(9e-6, 9e-6),
            "openai/gpt-test": chat(2e-6, 8e-6),
        })
        self.assertEqual(models["gpt-test"]["output_cost_per_token"], 8e-6)

    def test_conflicting_resellers_leave_model_unpriced(self):
        models = update_prices.build({
            "azure/grok-test": chat(1e-6, 2e-6),
            "vercel/grok-test": chat(3e-6, 4e-6),
        })
        self.assertNotIn("grok-test", models)

    def test_agreeing_entries_fill_in_each_other(self):
        models = update_prices.build({
            "azure/gemini-test": chat(1e-6, 2e-6),
            "vercel/gemini-test": chat(1e-6, 2e-6, cache_read_input_token_cost=1e-7),
        })
        self.assertEqual(models["gemini-test"]["cache_read_input_token_cost"], 1e-7)

    def test_keeps_only_tracked_chat_models_and_price_fields(self):
        models = update_prices.build({
            "claude-test-2": chat(1e-6, 5e-6, max_tokens=8192, input_cost_per_token_batches=5e-7,
                                  input_cost_per_token_above_200k_tokens=2e-6,
                                  provider_specific_entry={"fast": 6}),
            "claude-test-2@20250101": chat(1e-6, 5e-6),
            "llama-test": chat(1e-6, 1e-6),
            "gpt-image-test": {"mode": "image_generation", "input_cost_per_token": 1e-6, "output_cost_per_token": 1e-6},
            "claude-no-output": {"mode": "chat", "input_cost_per_token": 1e-6},
            "sample_spec": {"mode": "chat or completion"},
        })
        self.assertEqual(list(models), ["claude-test-2"])
        self.assertEqual(models["claude-test-2"], {
            "input_cost_per_token": 1e-6,
            "output_cost_per_token": 5e-6,
            "input_cost_per_token_above_200k_tokens": 2e-6,
            "fast_multiplier": 6,
        })

    def test_output_is_valid_json(self):
        text = update_prices.render(update_prices.build({"o9-test": chat(1e-6, 2e-6)}), "2026-11-27")
        self.assertIn("o9-test", json.loads(text)["models"])


if __name__ == "__main__":
    unittest.main()
