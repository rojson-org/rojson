import io

LOSSLESS = {"PNG", "BMP", "GIF"}
MODES = {"1": "RGB", "L": "RGB", "RGB": "RGB", "LA": "RGBA", "RGBA": "RGBA", "PA": "RGBA"}
OUTPUT_FORMATS = ("webp", "avif")
INPUT_FORMATS = ("PNG", "JPEG", "WEBP", "AVIF", "GIF", "BMP")


def _is_eight_bit(data, im):
    return not (im.format == "PNG" and data[24] == 16)


def _mode(im):
    if im.mode == "P":
        return "RGBA" if "transparency" in im.info else "RGB"
    if "transparency" in im.info and im.mode in ("1", "L", "RGB"):
        return "RGBA"
    return MODES.get(im.mode)


def image(data, *, quality=None, format="webp", max_pixels=25_000_000):
    """Makes an image smaller. Returns the same bytes if that is not possible. Requires Pillow.

    Without quality, every pixel stays the same. PNG, BMP and GIF images become lossless WebP. Other
    formats do not change.
    With quality (1 to 100), some detail is lost. The result uses format: "webp" or "avif".

    The color profile, EXIF and XMP are kept. Other metadata is not.
    Some images never change: animations, images with more than 8 bits per channel, and images with
    more than max_pixels pixels. A small file can hold a huge image, which needs a lot of memory.

    Accepts PNG, JPEG, WebP, AVIF, GIF and BMP. Raises ValueError for anything else.
    """
    if quality is not None and not 1 <= quality <= 100:
        raise ValueError("quality must be from 1 to 100")
    if format not in OUTPUT_FORMATS:
        raise ValueError(f"format must be one of: {', '.join(OUTPUT_FORMATS)}")
    try:
        from PIL import Image
    except ImportError as e:
        raise ImportError("rojson.image requires Pillow: pip install pillow") from e
    data = bytes(data)
    Image.init()
    try:
        im = Image.open(io.BytesIO(data), formats=[f for f in INPUT_FORMATS if f in Image.OPEN])
    except (OSError, SyntaxError, Image.DecompressionBombError) as e:
        raise ValueError("invalid image, or unsupported format") from e
    with im:
        if im.width * im.height > max_pixels:
            return data
        mode = _mode(im)
        if mode is None or getattr(im, "is_animated", False) or not _is_eight_bit(data, im):
            return data
        if abs(im.info.get("gamma", 1 / 2.2) - 1 / 2.2) > 0.001 and "icc_profile" not in im.info:
            return data
        metadata = {k: im.info[k] for k in ("icc_profile", "exif", "xmp") if im.info.get(k)}
        source_format = im.format
        try:
            pixels = im.convert(mode)
        except (OSError, SyntaxError) as e:
            raise ValueError("invalid image") from e

    def save(output_format, **options):
        out = io.BytesIO()
        try:
            pixels.save(out, output_format, **metadata, **options)
        except (OSError, ValueError, KeyError):
            return data
        return out.getvalue()

    candidates = [data]
    if quality is not None:
        candidates.append(save(format.upper(), quality=quality, **({"method": 4} if format == "webp" else {"speed": 8})))
    if source_format in LOSSLESS and 2 * len(candidates[-1]) > len(data):
        b = save("WEBP", lossless=True, exact=True, method=4, quality=75)
        if b is not data:
            with Image.open(io.BytesIO(b)) as result:
                if result.size == pixels.size and result.convert(mode).tobytes() == pixels.tobytes():
                    candidates.append(b)
    return min(candidates, key=len)
