# Third-party notices

These parts of Typefly come from other projects. They stay under their own licenses, **not** under
Typefly's license (LICENSE.md). Where a license below allows commercial use, that permission applies to
those parts as published by their authors.

## Dictionaries and word lists (`KeyboardUI/Resources/`)

| File | Sources | License |
|---|---|---|
| `pinyin_dict.txt` | AOSP PinyinIME (Apache 2.0); jieba, pinyin-data, phrase-pinyin-data, THUOCL (MIT); CC-CEDICT, Chinese Wikipedia titles via fcitx5-pinyin-zhwiki (CC BY-SA 4.0) | Our merged and modified Pinyin dictionary is provided under **CC BY-SA 4.0**. Details: `PINYIN_DICT_LICENSE.txt` |
| `pinyin_bigram.txt` | Word statistics counted from Tatoeba Mandarin sentences | CC BY 2.0 FR. Details: `PINYIN_DICT_LICENSE.txt` |
| `ja_dict.txt`, `ja_conn.bin` | Mozc (BSD 3-Clause), IPAdic (NAIST/ICOT license), SudachiDict (Apache 2.0) | See `JA_DICT_LICENSE.txt` |
| `words_en/ru/ko/vi/es/fr/de/pt.txt` | FrequencyWords by Hermit Dave (OpenSubtitles 2018) | Our filtered word lists are provided under **CC BY-SA 4.0**. Details: `WORDS_LICENSE.txt` |
| `words_th.txt` | PyThaiNLP TNC | CC0 |

CC BY-SA 4.0: https://creativecommons.org/licenses/by-sa/4.0/ (changed versions of these files must stay
under CC BY-SA 4.0 and credit the sources above).

`ja_phrases.txt` (common Japanese phrases) was written for Typefly and is covered by LICENSE.md.

## Windows speech recognition

- `WindowsIME/asr/typefly_asr.cpp` is Typefly's code; `WindowsIME/tools/build_asr.sh` compiles it together
  with **whisper.cpp** (MIT License, https://github.com/ggml-org/whisper.cpp), which is not included in this
  repository. The license is shipped in the installer as `WHISPER_LICENSE.txt`.
- The speech model (`ggml-small.bin`, OpenAI Whisper weights converted by the whisper.cpp project, MIT
  License) is downloaded by the user in Settings and is not included here.

## Runtimes bundled in the Windows build

- .NET runtime (MIT License, https://github.com/dotnet/runtime), bundled in the self-contained `Typefly.exe`.
- GCC / mingw-w64 runtime libraries, statically linked under the GCC Runtime Library Exception.
- The installer is built with NSIS (zlib/libpng license).
