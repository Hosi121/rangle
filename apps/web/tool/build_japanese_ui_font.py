"""Build the bundled Japanese UI fallback from the pinned Noto Sans JP font."""

import argparse
import hashlib
from io import BytesIO
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont


WEB = Path(__file__).resolve().parent.parent
SOURCE_SHA256 = "c2f3b4d463500a2ddcd3849cded1fceeb9fd6d1c32e6cbecd568453ba50fc68f"
FAMILY = "Rangle Japanese UI"
POSTSCRIPT = "RangleJapaneseUI-Regular"
DEMO_REGION_NAMES = "広州"


def ui_characters():
    # Keep kana, Japanese punctuation and half-width kana available for titles.
    characters = set(range(0x3000, 0x3100)) | set(range(0x31F0, 0x3200))
    characters.update(range(0xFF01, 0xFFF0))
    characters.update(map(ord, DEMO_REGION_NAMES))
    for path in (WEB / "lib").rglob("*.dart"):
        for char in path.read_text(encoding="utf-8"):
            codepoint = ord(char)
            if (0x3400 <= codepoint <= 0x9FFF or 0xF900 <= codepoint <= 0xFAFF or
                    0x20000 <= codepoint <= 0x2FA1F):
                characters.add(codepoint)
    return characters


def build(source):
    data = source.read_bytes()
    if hashlib.sha256(data).hexdigest() != SOURCE_SHA256:
        raise ValueError("Expected the pinned Noto Sans JP source listed in the font notice.")
    font = TTFont(BytesIO(data), recalcTimestamp=False)
    instantiateVariableFont(font, {"wght": 400}, inplace=True, updateFontNames=True)

    options = subset.Options()
    options.name_IDs = ["*"]
    options.name_languages = ["*"]
    subsetter = subset.Subsetter(options=options)
    subsetter.populate(unicodes=ui_characters())
    subsetter.subset(font)
    replacements = {
        1: FAMILY, 2: "Regular", 3: POSTSCRIPT, 4: f"{FAMILY} Regular",
        6: POSTSCRIPT, 16: FAMILY, 17: "Regular", 21: FAMILY, 22: "Regular",
    }
    for record in font["name"].names:
        if record.nameID in replacements:
            record.string = replacements[record.nameID]
    font.flavor = "woff2"
    return font


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    font = build(args.source)
    with args.output.open("xb") as output:
        font.save(output)
    print(f"{len(font.getBestCmap())} mapped characters, {args.output.stat().st_size:,} bytes")


if __name__ == "__main__":
    main()
