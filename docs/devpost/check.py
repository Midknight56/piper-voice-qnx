"""Validate the private entry draft against this checkout."""

import re
import sys
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import unquote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


ROOT = Path(__file__).resolve().parents[2]
DRAFT = ROOT / "docs/devpost/DRAFT.md"
FIELDS = (
    "Judging criteria at a glance",
    "In short",
    "What it does",
    "How it was built",
    "Challenges",
    "What we learned",
    "What is next",
    "Built with",
    "Upstream project URL",
    "Pull request URL",
    "Codelab",
    "Video guide",
)
LINK = re.compile(r"\[([^\]\n]+)\]\(([^)\s]+)\)")
URL = re.compile(r"https?://[^\s<>\[\]()`]+", re.I)
CRITERION = re.compile(r"^\*\*(.+?)\*\*\. +(.+)$", re.M)
NUMBER = re.compile(r"\b\d+(?:,\d{3})*(?:\.\d+)?\b")
# "AI", "model" and "agent" may describe the product. Vendor names and our process words may not.
BANNED = re.compile(r"\b(?:co[d]ex|clau[d]e|chatg[p]t|gem[i]ni|open[a]i|anthrop[i]c|cop[i]lot|workers?|lanes?|lead)\b", re.I)
OPENING_BANNED = re.compile(r"\b(?:simulated|sample|fake|test\s+data)\b", re.I)
WORD_DASH = re.compile(r"[^\W\d_][-\u2010-\u2015][^\W\d_]")
VIDEO_SCENE = re.compile(r"- (\d+) to (\d+) s\.\s+\S.*")


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def prose(text):
    text = LINK.sub(r"\1", text)
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    text = re.sub(r"`[^`\s]+/[^`\s]+`", "", text)
    text = text.replace("`io-snd`", "")
    return URL.sub("", text)


def local_file(target):
    link = urlsplit(target)
    path = unquote(link.path)
    if link.scheme or link.netloc or not path or path.startswith(("/", "\\")):
        return False
    file = (DRAFT.parent / path).resolve()
    return file.is_relative_to(ROOT) and file.is_file()


def codelab_field(text):
    for _, target in LINK.findall(text):
        if local_file(target):
            file = (DRAFT.parent / unquote(urlsplit(target).path)).resolve()
            if file.is_relative_to(ROOT / "codelab") and file.suffix == ".md":
                summary = prose(LINK.sub("", text)).strip()
                return bool(summary.rstrip(".").strip()) and summary.endswith(".")
    return False


def video_guide(text):
    lines = text.strip().splitlines()
    if not lines:
        return False
    previous_end = 0
    for line in lines:
        scene = VIDEO_SCENE.fullmatch(line.strip())
        if not scene:
            return False
        start, end = map(int, scene.groups())
        if start != previous_end or end <= start:
            return False
        previous_end = end
    return True


def check(text, readme):
    if not text.strip():
        return ["draft is empty"]

    errors = []
    opening, *parts = re.split(r"^## (.+)$", text, flags=re.M)
    headings = parts[::2]
    sections = dict(zip(headings, parts[1::2]))
    if headings != list(FIELDS):
        errors.append("fields are missing, repeated or out of order")
    for field in FIELDS:
        if not re.sub(r"<!--.*?-->", "", sections.get(field, ""), flags=re.S).strip():
            errors.append(f"missing field: {field}")

    lines = [line.strip() for line in opening.splitlines() if line.strip()]
    if not lines or lines[0] != "# Piper Speech Service":
        errors.append("title must be Piper Speech Service")
    tagline = lines[1] if len(lines) > 1 else ""
    if not prose(tagline).strip() or len(tagline) >= 200:
        errors.append("tagline must have 1 to 199 characters")
    if lines[2:] != [f"<!-- {len(tagline)} characters -->"]:
        errors.append("tagline character count is missing or incorrect")

    criteria = sections.get(FIELDS[0], "")
    readme_block = re.search(r"^## Judging criteria at a glance\n(.*?)(?=^## |\Z)", readme, re.M | re.S)
    names = [name for name, _ in CRITERION.findall(readme_block[1])] if readme_block else []
    rows = CRITERION.findall(criteria)
    if len(names) != 4 or [name for name, _ in rows] != names:
        errors.append("criteria names or order differ from README.md")
    if CRITERION.sub("", criteria).strip():
        errors.append("criteria must contain one paragraph per heading")
    for name, paragraph in rows:
        links = [target for label, target in LINK.findall(paragraph) if label == "Check it"]
        if len(links) != 1 or not local_file(links[0]):
            errors.append(f"{name}: Check it must link to a file in this repository")
        if not NUMBER.findall(prose(paragraph)):
            errors.append(f"{name}: expected at least one number")

    # The official criterion names are exempt from the draft wording rules.
    criteria_prose = CRITERION.sub(
        lambda row: row[2] if row[1] in names else row[0], criteria
    )
    body = opening + criteria_prose + "\n".join(sections.get(field, "") for field in FIELDS[1:])
    if match := BANNED.search(prose(body)):
        errors.append(f"banned word: {match[0]}")
    if match := OPENING_BANNED.search(prose(opening + criteria)):
        errors.append(f"banned opening word: {match[0]}")
    if WORD_DASH.search(prose(body)):
        errors.append("dash between words")

    open_source = readme.split("## Open source", 1)[1].split("\n## ", 1)[0] if "## Open source" in readme else ""
    opened = re.findall(r"https://github\.com/[\w.-]+/[\w.-]+/pull/\d+", open_source)
    if not opened or sections.get("Pull request URL", "").split() != opened:
        errors.append("Pull request URL must list the README Open source pull requests, one per line")
    if not codelab_field(sections.get("Codelab", "")):
        errors.append("Codelab must link to a Markdown file in codelab/ and describe what it teaches")
    if not video_guide(sections.get("Video guide", "")):
        errors.append("Video guide must list consecutive scenes as '- 0 to 10 s. Description.'")

    upstream = re.search(r"^\s*- \[Piper\]\(([^)]+)\)", readme, re.M)
    if not upstream or sections.get("Upstream project URL", "").strip() != upstream[1]:
        errors.append("upstream project URL differs from README.md")

    for _, target in LINK.findall(text):
        if not URL.fullmatch(target) and not local_file(target):
            errors.append(f"missing or invalid repository path: {target}")
    urls = list(dict.fromkeys(URL.findall(text)))
    if len(urls) > 10:
        errors.append("more than 10 external links")
    if errors:
        return errors

    opener = build_opener(NoRedirect())
    for url in urls:
        try:
            try:
                with opener.open(Request(url, method="HEAD", headers=BROWSER), timeout=15) as response:
                    status = response.status
            except HTTPError as error:
                if error.code != 405:
                    raise
                # Some servers refuse HEAD but serve the page to a normal request.
                with opener.open(Request(url, headers=BROWSER), timeout=30) as response:
                    status = response.status
            if status != 200:
                errors.append(f"{url}: HTTP {status}")
        except (URLError, TimeoutError, ValueError) as error:
            errors.append(f"{url}: {error}")
    return errors


# Some public sites refuse requests that do not name a browser.
# The check reads only the status, so a compressed body is never decoded.
BROWSER = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) "
                  "Chrome/131.0.0.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9",
    "Accept-Encoding": "gzip, deflate, br",
    "Sec-Fetch-Dest": "document",
    "Sec-Fetch-Mode": "navigate",
    "Sec-Fetch-Site": "none",
    "Upgrade-Insecure-Requests": "1",
}


def main():
    draft = DRAFT.read_text(encoding="utf-8") if DRAFT.exists() else ""
    errors = check(draft, (ROOT / "README.md").read_text(encoding="utf-8"))
    for error in errors:
        print(f"FAIL: {error}")
    if errors:
        return 1
    print("PASS: draft fields, wording and links")
    return 0


if __name__ == "__main__":
    sys.exit(main())
