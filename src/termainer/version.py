import re

VERSION = "0.5.3"


def _to_display(v: str) -> str:
    for tag, label in [("a", "alpha"), ("b", "beta"), ("rc", "rc")]:
        v = re.sub(rf"{tag}(\d+)$", rf"-{label}\1", v)
    return v


VERSION_DISPLAY = _to_display(VERSION)
