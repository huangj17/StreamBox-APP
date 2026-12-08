import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "release_notes", Path(__file__).resolve().parents[1] / "extract_release_notes.py",
)
release_notes = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release_notes)

CHANGELOG = """# 更新日志

简介。

## [v1.1.0] — 2026-12-07

### 新功能

- 第一条

## [v1.0.0] — 2026-12-01

- 首个版本

[v1.1.0]: https://example.com/v1.1.0
[v1.0.0]: https://example.com/v1.0.0
"""


class ReleaseNotesTest(unittest.TestCase):
    def test_extracts_section_up_to_next_heading(self):
        self.assertEqual(release_notes.extract(CHANGELOG, "v1.1.0"), "### 新功能\n\n- 第一条\n")

    def test_last_section_stops_before_link_definitions(self):
        self.assertEqual(release_notes.extract(CHANGELOG, "v1.0.0"), "- 首个版本\n")

    def test_heading_without_brackets(self):
        self.assertEqual(release_notes.extract("## v2.0.0\n\n- 改动\n", "v2.0.0"), "- 改动\n")

    def test_tag_must_match_whole_version(self):
        with self.assertRaises(LookupError):
            release_notes.extract(CHANGELOG, "v1.1")
        with self.assertRaises(LookupError):
            release_notes.extract("## [v1.1.0-beta.1]\n\n- 预览\n", "v1.1.0")

    def test_missing_or_empty_section(self):
        with self.assertRaises(LookupError):
            release_notes.extract(CHANGELOG, "v9.9.9")
        with self.assertRaises(LookupError):
            release_notes.extract("## [v3.0.0]\n\n## [v2.0.0]\n\n- 旧版\n", "v3.0.0")

    def test_every_repository_changelog_version_has_notes(self):
        changelog = (Path(__file__).resolve().parents[3] / "CHANGELOG.md").read_text(encoding="utf-8")
        tags = [line.split("]")[0][4:] for line in changelog.splitlines() if line.startswith("## [v")]
        self.assertTrue(tags)
        for tag in tags:
            with self.subTest(tag=tag):
                notes = release_notes.extract(changelog, tag)
                self.assertNotIn("\n## ", notes)
                self.assertFalse(any(release_notes.LINK_DEFINITION.match(line) for line in notes.splitlines()))


if __name__ == "__main__":
    unittest.main()
