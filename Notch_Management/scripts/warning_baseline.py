#!/usr/bin/env python3
"""Compiler warning baseline — detect new warnings instead of gating on a raw count.

A warning is keyed by repo-relative path + message (line/column stripped, so edits that
shift lines do not count as new). Only primary diagnostics are counted: xcodebuild also
echoes each warning inside its source excerpt and repeats some lines verbatim, and tool
lines such as appintentsmetadataprocessor carry timestamps.

Usage:
  warning_baseline.py check  <build.log> <baseline.tsv> <root>   # exit 1 on new warnings
  warning_baseline.py update <build.log> <baseline.tsv> <root>   # rewrite baseline
  warning_baseline.py report <build.log> <root>
"""
from collections import Counter
from pathlib import Path
import re
import sys

PRIMARY = re.compile(r"^(?P<path>/[^:]+\.swift|<unknown>):\d+(?::\d+)?: warning: (?P<msg>.+)$")


def root_prefixes(root):
    """/tmp, /var 등은 /private 아래의 심볼릭 링크라 로그에 두 표기가 섞일 수 있다."""
    root = str(root).rstrip("/") + "/"
    alt = root[len("/private"):] if root.startswith("/private/") else "/private" + root
    return (root, alt)


def normalize(text, root):
    prefixes = root_prefixes(root)
    seen, counts = set(), Counter()
    for line in text.splitlines():
        match = PRIMARY.match(line)
        if not match or line in seen:
            continue
        seen.add(line)
        path = match["path"]
        for prefix in prefixes:
            if path.startswith(prefix):
                path = path[len(prefix):]
                break
        message = re.sub(r"\s+", " ", match["msg"]).strip()
        counts[f"{path}\t{message}"] += 1
    return counts


def load(baseline):
    counts = Counter()
    for line in Path(baseline).read_text().splitlines():
        if not line or line.startswith("#"):
            continue
        count, key = line.split("\t", 1)
        counts[key] = int(count)
    return counts


def dump(counts, baseline):
    header = ("# 컴파일러 경고 기준선 — scripts/warning_baseline.py가 생성한다. 직접 편집하지 말 것.\n"
              "# 형식: <개수>\\t<저장소 상대 경로>\\t<메시지> (줄·열 번호 제외)\n")
    body = "".join(f"{counts[key]}\t{key}\n" for key in sorted(counts))
    Path(baseline).write_text(header + body)


def compare(baseline, current):
    new = {key: current[key] - baseline.get(key, 0) for key in current if current[key] > baseline.get(key, 0)}
    resolved = {key: baseline[key] - current.get(key, 0) for key in baseline if baseline[key] > current.get(key, 0)}
    return new, resolved


def main(argv):
    command = argv[1] if len(argv) > 1 else ""
    if command == "report" and len(argv) == 4:
        counts = normalize(Path(argv[2]).read_text(errors="replace"), argv[3])
        for key, count in counts.most_common():
            print(f"{count:4d}  {key.replace(chr(9), '  ')}")
        print(f"총 {sum(counts.values())}건 (고유 {len(counts)}종)")
        return 0
    if command not in ("check", "update") or len(argv) != 5:
        print(__doc__, file=sys.stderr)
        return 64
    log, baseline, root = argv[2], argv[3], argv[4]
    current = normalize(Path(log).read_text(errors="replace"), root)
    if command == "update":
        dump(current, baseline)
        print(f"기준선 갱신: {sum(current.values())}건 → {baseline}")
        return 0
    base = load(baseline)
    new, resolved = compare(base, current)
    print(f"  기준선 {sum(base.values())}건 · 현재 {sum(current.values())}건 · 신규 {sum(new.values())}건 · 해소 {sum(resolved.values())}건")
    for key, delta in sorted(new.items()):
        print(f"  [신규 +{delta}] {key.replace(chr(9), '  ')}")
    for key, delta in sorted(resolved.items()):
        print(f"  [해소 -{delta}] {key.replace(chr(9), '  ')}")
    if new:
        print("신규 경고가 있습니다. 경고를 없애세요 (기준선을 올려 덮지 말 것).", file=sys.stderr)
        return 1
    if resolved:
        print("  경고가 줄었습니다 — `scripts/ci-warning-gate.sh --update-baseline`으로 개선을 고정하세요.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
