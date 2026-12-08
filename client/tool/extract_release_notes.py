#!/usr/bin/env python3
"""从 CHANGELOG.md 取出某个 tag 的段落，作为 GitHub Release 说明。

段落从 `## [vX.Y.Z]`（方括号可省）开始，到下一个 `## ` 标题或文末的链接定义为止。
找不到该版本或段落为空时以非零状态退出，由发版工作流退回 GitHub 自动生成的说明。
"""

import argparse
import re
import sys
from pathlib import Path

LINK_DEFINITION = re.compile(r"^\[[^\]]+\]:\s")


def extract(changelog: str, tag: str) -> str:
    heading = re.compile(rf"^##\s+\[?{re.escape(tag)}\]?(\s|$)")
    lines = changelog.splitlines()
    start = next((i for i, line in enumerate(lines) if heading.match(line)), None)
    if start is None:
        raise LookupError(f"CHANGELOG has no section for {tag}")
    section = []
    for line in lines[start + 1:]:
        if line.startswith("## ") or LINK_DEFINITION.match(line):
            break
        section.append(line)
    notes = "\n".join(section).strip()
    if not notes:
        raise LookupError(f"CHANGELOG section for {tag} is empty")
    return notes + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--changelog", required=True, type=Path)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        notes = extract(args.changelog.read_text(encoding="utf-8"), args.tag)
    except (OSError, LookupError) as error:
        print(error, file=sys.stderr)
        return 1
    args.output.write_text(notes, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
