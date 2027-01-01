"""Check local metadata and make an offline, read-only review page."""
import json
from html import escape
from pathlib import Path
from struct import unpack

ROOT = Path(__file__).resolve().parent
LOCALES = {
    "en-US": "英语（美国）", "en-GB": "英语（英国）",
    "zh-Hans": "简体中文", "zh-Hant": "繁體中文",
    "ja": "日本語", "ko": "한국어", "es-MX": "西语（墨西哥）", "pt-BR": "葡语（巴西）"
}
FIELDS = {
    "name": ("名称", 30), "subtitle": ("副标题", 30),
    "promotional_text": ("推广文本", 170), "keywords": ("关键词", 100),
    "description": ("描述", 4000), "release_notes": ("此版本的新增内容", 4000),
    "support_url": ("技术支持网址", None), "marketing_url": ("营销网址", None),
    "privacy_url": ("隐私政策网址", None)
}


def check_jpeg(file, expected):
    with file.open('rb') as stream:
        if stream.read(2) != b'\xff\xd8':
            raise ValueError(file)
        while stream.read(1) == b'\xff':
            code = stream.read(1)
            length = unpack('>H', stream.read(2))[0]
            if code in (b'\xc0', b'\xc1', b'\xc2'):
                bits, height, width, channels = unpack('>BHHB', stream.read(6))
                if (width, height) == expected and bits == 8 and channels == 3:
                    return
                break
            stream.seek(length - 2, 1)
    raise ValueError(f"Check JPEG dimensions or colour channels in {file}")


def collect():
    result = {}
    captions = json.loads((ROOT / "captions.json").read_text(encoding="utf-8"))
    if captions.keys() != LOCALES.keys():
        raise ValueError("Missing or unexpected locales")
    for locale, label in LOCALES.items():
        texts = []
        for key, (field, limit) in FIELDS.items():
            file = ROOT / "metadata" / locale / f"{key}.txt"
            value = file.read_text(encoding="utf-8").strip()
            size = len(value.encode()) if key == "keywords" else len(value)
            if not value or (limit and size > limit) or (not limit and not value.startswith("https://")):
                raise ValueError(f"Check {file}, length {size}")
            counter = f"{size} / {limit}" if limit else ''
            if key == "keywords":
                counter += " 字节"
            texts.append([field, value, counter])
        pictures = sorted((ROOT / "screenshots" / locale).glob("iphone-*.jpg"))
        if len(pictures) != 3 or len(captions[locale]) != 3:
            raise ValueError(f"Missing assets for {locale}")
        for file in pictures:
            check_jpeg(file, (1320, 2868))
        result[locale] = dict(label=label, fields=texts, titles=captions[locale],
                              images=[p.relative_to(ROOT).as_posix() for p in pictures])
    return result


def page(entries):
    options = ''.join(f'<option value="{code}">{escape(row["label"])} · {code}</option>'
                      for code, row in entries.items())
    template = (ROOT / 'review-template.html').read_text(encoding='utf-8')
    payload = json.dumps(entries, ensure_ascii=False).replace('<', r'\u003c')
    return template.replace('<!--LOCALES-->', options).replace('/*LOCAL_DATA*/', payload)


if __name__ == "__main__":
    data = collect()
    (ROOT / "review.html").write_text(page(data), encoding="utf-8")
    print(f"Reviewed {len(data)} localisations, {len(data)*len(FIELDS)} fields and 24 iPhone images.")
