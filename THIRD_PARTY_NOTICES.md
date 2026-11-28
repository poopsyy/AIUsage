# Third-party notices

AI Usage is not affiliated with Anthropic or OpenAI. Their names and logos are used only to label the services the app reads. They belong to their owners and are not covered by this project's MIT license.

## Logos in the app

Stored in `Sources/AIUsage/Resources/ProviderLogos/` and loaded from the app bundle.

| File | Source |
| --- | --- |
| `claude.png` | A 256 px render of the orange header mark from [Claude](https://claude.com/), retrieved October 23, 2026. Path and color unchanged. |
| `codex-light.png` | `icon-codex-light.png` from the ChatGPT macOS app, version `26.1013.40934`, unmodified. |
| `codex-dark.png` | `icon-codex-dark-color.png` from the same app, unmodified. |

See the [Codex product page](https://openai.com/codex/) and OpenAI's [brand guidelines](https://openai.com/brand/).

## Code and data from other projects

**t3code** ([pingdotgg/t3code](https://github.com/pingdotgg/t3code)). MIT license, Copyright (c) 2026 T3 Tools Inc. AI Usage ports its logic for reading Claude's usage endpoint and free resets, for reading Claude Code and Codex logs into token counts, and for matching model names to prices. It also follows the model-matching rules of `usagePricing.ts` in `scripts/update-prices.py`.

**zstd** ([facebook/zstd](https://github.com/facebook/zstd)), version 1.5.7, linked into the app to read Codex's compressed session logs. BSD license, Copyright (c) Meta Platforms, Inc. and affiliates. The license text is in the zstd repository.

**LiteLLM** ([BerriAI/litellm](https://github.com/BerriAI/litellm)). MIT license, Copyright (c) 2023 Berri AI. `Sources/UsageCore/Resources/model-prices.json` is trimmed from its `model_prices_and_context_window.json` and built into the app. `scripts/update-prices.py` regenerates it.
