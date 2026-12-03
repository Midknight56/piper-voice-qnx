import argparse
import re
import sys
from datetime import date
from pathlib import Path
from urllib.parse import unquote, urlsplit


CODELAB = Path(__file__).resolve().parent
ROOT = CODELAB.parent
FIELDS = ("summary", "id", "categories", "tags", "status", "published", "authors")
LEVELS = {"beginner", "intermediate", "advanced"}
COMMENTS = re.compile(r"<!--.*?-->", re.DOTALL)
FENCES = re.compile(r"(?ms)^ {0,3}(`{3,}|~{3,})[^\n]*\n.*?^ {0,3}\1[ 	]*$")
INLINE_CODE = re.compile(r"(`+)[^`\n]+\1")
LINK = re.compile(r"\]\(\s*(?:<([^>\n]+)>|([^\s)]+))")
REFERENCE = re.compile(r"(?m)^ {0,3}\[[^\]\n]+\]:\s*(?:<([^>\n]+)>|(\S+))")
DASH = re.compile(r"[^\W_]\s*[-\u2010-\u2015]\s*[^\W_]")
NAMES = re.compile(
    r"\b(?:" + "|".join(("a" + "i", "open" + "ai", "chat" + "gpt", "gpt",
                         "clau" + "de", "co" + "dex", "an" + "thropic", "ge" + "mini"))
    + r"|(?:l\d+[- ]|helper-)[\w-]+|(?:worker|lane)[ -]+\d+[\w-]*)\b",
    re.IGNORECASE,
)


def markdown_errors(path, source):
    body = COMMENTS.sub("", source)
    body = FENCES.sub("", body)
    prose = re.sub(r"(?m)^(?:id|published):.*$", "", body)

    for pattern in (LINK, REFERENCE):
        for match in pattern.finditer(prose):
            target = match[1] or match[2]
            url = urlsplit(target)
            if url.scheme in {"http", "https"} and url.netloc:
                continue
            if url.scheme or url.netloc:
                yield f"unsupported link: {target}"
                continue
            if not url.path:
                continue
            relative = unquote(url.path)
            linked = ROOT / relative.lstrip("/") if relative.startswith("/") else path.parent / relative
            linked = linked.resolve()
            if not linked.is_relative_to(ROOT) or not linked.exists():
                yield f"missing repo link: {target}"
        prose = pattern.sub("" if pattern == REFERENCE else "]", prose)

    if match := DASH.search(INLINE_CODE.sub("", prose)):
        yield f"dash between words: {match[0]}"
    if match := NAMES.search(prose):
        yield f"forbidden name: {match[0]}"


def lab_errors(path, source):
    header, _, body = source.partition("\n\n")
    metadata = {}
    for line in header.splitlines():
        key, colon, value = line.partition(":")
        if not colon or key not in FIELDS or key in metadata:
            yield f"invalid metadata line: {line}"
            continue
        metadata[key] = value.strip()

    missing = [key for key in FIELDS if not metadata.get(key)]
    if missing:
        yield f"missing metadata: {', '.join(missing)}"
    if metadata.get("id", path.stem) != path.stem or path.stem != path.parent.name:
        yield "id must match the folder and file name"
    if "tags" in metadata:
        levels = [tag.strip() for tag in metadata["tags"].split(",") if tag.strip() in LEVELS]
        if len(levels) != 1:
            yield "tags must include exactly one difficulty"
    if "status" in metadata and metadata["status"] != "Published":
        yield "status must be Published"
    if "published" in metadata:
        try:
            date.fromisoformat(metadata["published"])
        except ValueError:
            yield "published must be a date in YYYY-MM-DD format"
        else:
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", metadata["published"]):
                yield "published must be a date in YYYY-MM-DD format"
    if "authors" in metadata and metadata["authors"] != "Adrian Ferguson":
        yield "authors must be Adrian Ferguson"

    steps = re.split(r"(?m)^## (.+)$", FENCES.sub("", COMMENTS.sub("", body)))
    if len(steps) == 1:
        yield "no steps with Duration"
    for heading, content in zip(steps[1::2], steps[2::2]):
        if not re.search(r"(?m)^Duration: \d{2}:[0-5]\d[ 	]*$", content):
            yield f"missing or invalid Duration for {heading}"


def main():
    parser = argparse.ArgumentParser(description="Check lab metadata, steps, links and prose.")
    parser.add_argument("lab", nargs="*", type=Path)
    args = parser.parse_args()
    labs = args.lab or sorted(CODELAB.glob("*/*.md"))
    if not labs:
        parser.exit(1, "FAIL no lab files found\n")
    failed = False
    paths = labs if args.lab else [*labs, CODELAB / "README.md"]
    for path in paths:
        path = path.resolve()
        try:
            source = path.read_text(encoding="utf-8")
            errors = list(markdown_errors(path, source))
            if path != CODELAB / "README.md":
                errors[:0] = lab_errors(path, source)
        except (OSError, ValueError) as error:
            errors = [str(error)]
        for error in errors:
            print(f"FAIL {path.name}: {error}", file=sys.stderr)
        if errors:
            failed = True
        else:
            print(f"PASS {path.name}")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
