# Provider logos

The logos in `AILimits/Shared/ProviderLogos.xcassets` (used by the app and the widget) are trademarks of their owners. AI Limits uses them only to identify the provider a card belongs to. They are not covered by the license of this repository, and their use does not imply any endorsement.

Retrieved in December 2026. No logo was redrawn. Unless noted, the only changes are syntactic (path arc flags separated and `em` sizes made absolute, because Apple's SVG renderer needs it; `currentColor` replaced by black or white for light and dark mode).

| Logo | Source | Format | Terms / notes |
|---|---|---|---|
| Claude, Anthropic | [Anthropic press kit](https://www.anthropic.com/press-kit) | SVG | Official press kit |
| Gemini | Google (`gstatic.com`, Gemini sparkle) | SVG | Google trademark; no logo-specific terms found |
| Antigravity | [Antigravity press page](https://antigravity.google/press/) | PNG | Google trademark; no logo-specific terms found. PNG because the SVG relies on blur filters Apple's renderer ignores |
| OpenRouter | [OpenRouter brand page](https://openrouter.ai/brand) | SVG | Don't stretch, recolor or remix |
| Vercel | [Vercel brand page](https://vercel.com/geist/brands) | SVG | No modification; contact Vercel for uses the page doesn't cover |
| Hugging Face | [Hugging Face brand page](https://huggingface.co/brand) | SVG | No terms text found |
| ElevenLabs | [ElevenLabs brand page](https://elevenlabs.io/brand) | SVG | Dark mode: same symbol in white |
| Together AI | [Together brand page](https://www.together.ai/brand) | SVG | No terms text found |
| Mistral AI | `https://mistral.ai/favicon.svg` | SVG | The provider's own site icon |
| Groq | `https://groq.com/favicon.svg` | SVG | The provider's own site icon |
| Fireworks AI | `https://fireworks.ai/icon.svg` | SVG | The provider's own site icon |
| DeepInfra | `https://deepinfra.com` (symbol in the page) | SVG | The provider's own site symbol |
| Novita AI | `https://novita.ai/logo/logo_small.svg` | SVG | Dark mode: same symbol in white |
| Stability AI | `https://stability.ai` (site icon) | PNG | The provider's own site icon; no vector version found |
| DeepSeek, Kimi, MiniMax | [`@lobehub/icons-static-svg` 1.107.0](https://www.npmjs.com/package/@lobehub/icons-static-svg) | SVG | Files MIT-licensed, marks belong to the providers. Compared visually with the icons on the providers' own sites |
| xAI | [`@lobehub/icons-static-svg` 1.107.0](https://www.npmjs.com/package/@lobehub/icons-static-svg) | SVG | File MIT-licensed, mark belongs to xAI. Not compared with an official file and brand terms not read (xAI's site refused the request) |

## Neutral symbols instead of logos

These brands require permission before their logo may be used, so the app shows a generic system symbol and this repository contains no artwork of theirs.

| Brand | Symbol | Terms |
|---|---|---|
| OpenAI (OpenAI API, ChatGPT) | Speech bubble | [OpenAI brand page](https://openai.com/brand/): "Don't use the logo without permission or outside OpenAI's terms." |
| GitHub (GitHub Copilot) | Code brackets | [GitHub Brand Toolkit](https://brand.github.com): "Do not use GitHub trademarks, logos, or artwork without GitHub's prior written permission." |

Once permission is granted, add the official file as `Logo-openai.imageset` or `Logo-github.imageset` and remove the case from `placeholderSymbol` in `ProviderLogo.swift`.

If an owner objects to the use, remove the image set and give the provider a symbol in `placeholderSymbol` in `ProviderLogo.swift`.
