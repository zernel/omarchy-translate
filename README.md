# Translate for Omarchy

A Bob-style Chinese ↔ English translation popup for Omarchy, backed by any
OpenAI-compatible `/chat/completions` API. The interface is in Chinese.

![Translate](preview.png)

Highlight text and press a shortcut, or open an empty window, paste, and press
`Enter`. The translation appears in the same popup and can be copied with one
key.

## Features

- **ALT + Z** opens an empty translation window; paste and press `Enter`.
- **ALT + SHIFT + Z** translates the current selection immediately.
- **Auto direction**: Chinese input goes to English, anything else goes to
  Chinese. A button in the header fixes the direction.
- **Pin**: the 固定 button keeps the window on screen after it loses focus.
  Clicks outside the card go to the windows beneath, so you can keep a
  translation beside your work. Press it again, `Esc`, or the shortcut to close.
- **Bar icon**: left click opens the empty window, right click opens settings.
- **OpenAI-compatible**: base URL, API key, model, temperature and extra
  instructions are configurable. Works with OpenAI, DeepSeek, Ollama, LM Studio
  and other compatible endpoints. The key may be empty for local services.
- **Reasoning-model friendly**: temperature is omitted when blank and dropped
  automatically if a model rejects it (for example `gpt-6-luna`).
- **No telemetry**, no requests other than the translation call.

## Install

Requires Omarchy 4.5 or newer.

```bash
omarchy plugin add https://github.com/zernel/omarchy-translate.git --enable
```

Then add the shortcuts to `~/.config/hypr/bindings.lua`:

```lua
o.bind("ALT + Z", "Translate (empty)", "omarchy-shell shell toggle zernel.translate '{\"mode\":\"new\"}'")
o.bind("ALT + SHIFT + Z", "Translate", { panel = "zernel.translate" })
```

Apply them with `hyprctl reload`. The bar icon is added by `--enable`; you can
move it with `omarchy bar move zernel.translate --section right`.

## Usage

| Key | Action |
| --- | --- |
| `ALT + Z` | Open an empty window, paste text, then `Enter` |
| `ALT + SHIFT + Z` | Translate the current selection |
| `Enter` | Translate |
| `Shift + Enter` | New line in the input box |
| `Ctrl + Enter` | Copy the translation |
| `Esc` | Close, or return from settings |
| 固定 (pin) button | Keep the window open while you use other windows |
| Bar left click | Open an empty window |
| Bar right click | Open settings |

Pressing the shortcut again closes the popup.

## Settings

First use, or right-click the bar icon. Fields:

- **Base URL** — for example `https://api.openai.com/v1`. The plugin appends
  `/chat/completions`; a full endpoint URL also works.
- **API key** — leave empty for local services that need no key.
- **Model** — for example `gpt-4o-mini`, `deepseek-chat`, or a local model name.
- **temperature** — leave empty to omit it. Reasoning models often accept only
  their default value; a rejected temperature is retried without it.
- **Extra instructions** — appended to the translation prompt, for example
  "keep technical terms untranslated".

Settings are stored in `~/.config/omarchy/translate.json`:

```json
{
  "baseUrl": "https://api.openai.com/v1",
  "apiKey": "sk-...",
  "model": "gpt-4o-mini",
  "temperature": null,
  "systemPrompt": "",
  "timeout": 60,
  "target": "auto"
}
```

The file is created with owner-only permissions (`600`).

## Screen OCR

Omarchy's built-in OCR shortcut is `SUPER + CTRL + PRINT`: select a screen
region and the recognized text goes to the clipboard. Then press `ALT + Z`,
paste with `Ctrl+V`, and translate with `Enter`.

Chinese OCR needs the `tesseract-data-chi_sim` data package and
`OMARCHY_OCR_LANGS` set accordingly.

## Dependencies

- `curl` and `jq`
- `wl-clipboard` (`wl-paste`, `wl-copy`; ships with Omarchy)
- Optional: Tesseract with Chinese data for the OCR workflow above

## Privacy and security

- The text you translate is sent only to the base URL in your configuration,
  authenticated with your key. Remote endpoints must use `https://`; plain
  `http://` is accepted only for loopback services (localhost, 127.0.0.1, ::1).
- The key is stored unencrypted in `~/.config/omarchy/translate.json` with
  `600` permissions. The key, the source text, and the prompt are handed to
  `curl` and `jq` through owner-only temporary files, never as process
  arguments.
- Like every Omarchy shell plugin, this runs unsandboxed inside
  `omarchy-shell`. Review the source before installing.

## Remove

```bash
omarchy plugin remove zernel.translate
```

Remove the two `o.bind` lines from `~/.config/hypr/bindings.lua`, then delete
the settings and key:

```bash
rm -f ~/.config/omarchy/translate.json
```

## License

MIT. See [LICENSE](LICENSE).
