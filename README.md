# MaccyXT

Clipboard history, snippets and Quick Search for **macOS 14+**. Based on [Maccy](https://github.com/p0deje/Maccy).

**[Download MaccyXT](https://github.com/oskarraszkiewicz/MaccyXT/releases)** · Unzip and open **MaccyXT.app**.

<p align="center">
  <img src="assets/clipboard.png" width="720" alt="MaccyXT clipboard history and image preview">
</p>

**⌘⇧C** Clipboard history · **⌘Space** Quick Search · **⌃⌘Space** Emoji & characters

<p align="center">
  <img src="assets/characters.png" width="48%" alt="Emoji and character picker">
  <img src="assets/snippets.png" width="48%" alt="Snippet fields and live preview">
</p>

History stays on your Mac. ⌥-click the menu bar icon to pause recording.

**Drag and drop from history.** Press ⌘⇧C, then drag text, an image or a file directly into a compatible app. For example, drop a copied screenshot into a message or attach a file to an email without finding it in Finder again.

## What MaccyXT adds to Maccy

- **Quick Search** goes beyond clipboard history. Launch apps, find files in folders you choose, calculate expressions and convert units or currencies. Give frequent results an alias or a keyboard shortcut.
- **Snippets** turn repeated text into templates. Fill in the fields, check the live preview and insert the result. Assign a global shortcut to a snippet you use often.
- **Scripts and text transformers** let you run a command on a copied entry. For example, format JSON and keep both the original and the formatted text in history.
- **Emoji & Characters** searches Unicode offline in English and Polish. Pick a skin tone or type a single letter to find accented variants.

## Search benchmarks

How long does it take to scan a long clipboard entry when the match is at the very end, or not there at all?

| Case-insensitive ASCII search | MaccyXT matcher | Foundation `String.range` |
| --- | ---: | ---: |
| Match at the end | 20.29 ms | 1,494.39 ms |
| No match | 20.76 ms | 1,449.51 ms |

Each time covers **16 scans** of about 768 KiB of synthetic text. Median of seven samples after warm-up on an Apple M2, macOS 27.3.1, compiled with `swiftc -O`. This measures the search routine. [Run the benchmark](Scripts/benchmarks/measure_search_matcher.sh) with `sh Scripts/benchmarks/measure_search_matcher.sh`.

[Changelog](CHANGELOG.md) · [MIT](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.txt) · [Unicode license](Maccy/Resources/Unicode/LICENSE.txt)
