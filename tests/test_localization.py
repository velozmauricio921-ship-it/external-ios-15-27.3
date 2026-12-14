import json
import plistlib
import re
import unittest
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ENTRY = re.compile(r'^("(?:\\.|[^"\\])*")\s*=\s*("(?:\\.|[^"\\])*");$')
PLACEHOLDER = re.compile(r"%(?:\d+\$)?[-+ #0']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(?:hh|ll|[hljztLq])?[@diuoxXfFeEgGaAcCsSpn%]")
INTENT_PARAMETER = re.compile(r"\$\{\w+\}")


def read_table(path: Path) -> dict[str, str]:
    entries = {}
    for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not line or line.startswith("/*"):
            continue
        match = ENTRY.match(line)
        if not match:
            raise AssertionError(f"{path.name}:{line_number}: malformed .strings entry")
        # iOS reads "\u2192" in a .strings file as the text "u2192" (only
        # "\U" is an escape there), while json.loads below would decode it:
        # such a key never matches at run time.
        if re.search(r"\\u[0-9a-fA-F]{4}", line):
            raise AssertionError(f"{path.parent.name}/{path.name}:{line_number}: \\uXXXX is not an escape in .strings; write the character")
        key = json.loads(match.group(1))
        value = json.loads(match.group(2))
        if key in entries:
            raise AssertionError(f"{path.name}:{line_number}: duplicate key {key!r}")
        entries[key] = value
    return entries


POSITION = re.compile(r"^%(\d+)\$")


def argument_types(value: str, where: str) -> list[str]:
    """The placeholders of a translation in argument order.

    A translation may reorder the arguments with positional specifiers
    ("%2$@ ... %1$@"): then every placeholder must carry a position, the
    positions must be 1..n once each, and the type at each position is what
    the English key has there.
    """
    found = PLACEHOLDER.findall(value)
    real = [item for item in found if item != "%%"]
    positions = [POSITION.match(item) for item in real]
    if not any(positions):
        return found
    if not all(positions) or len(real) != len(found):
        raise AssertionError(f"{where}: positional and plain placeholders are mixed")
    numbered = sorted((int(match.group(1)), POSITION.sub("%", item)) for match, item in zip(positions, real))
    if [number for number, _ in numbered] != list(range(1, len(numbered) + 1)):
        raise AssertionError(f"{where}: positions must be 1..{len(numbered)}, once each")
    return [item for _, item in numbered]


LANGUAGES = (
    "zh-Hans", "de", "ar", "it", "es", "ko", "pt-BR", "ru", "pl", "tr", "th", "vi", "ja",
    "fr", "nl", "sv", "da", "nb", "fi", "cs", "sk", "hu", "ro", "el", "he", "uk", "id", "ms",
    "hi", "bn", "ta", "ur", "fa", "bg", "hr", "sr", "sl", "et", "lv", "lt", "is", "ca", "fil",
)
NEW_LANGUAGES = (
    "bg", "bn", "ca", "cs", "da", "el", "et", "fa", "fi", "fil", "fr", "he", "hi", "hr", "hu",
    "id", "is", "lt", "lv", "ms", "nb", "nl", "ro", "sk", "sl", "sr", "sv", "ta", "uk", "ur",
)
# Embeddings, overrides and isolates can hide or reorder text; the plain
# LRM/RLM marks are allowed (Arabic uses LRM before a path like /private/var).
BIDI_CONTROLS = re.compile("[\u202a-\u202e\u2066-\u2069]")


class LocalizationTests(unittest.TestCase):
    def test_every_language_matches_english(self):
        english = read_table(ROOT / "en.lproj/Localizable.strings")
        for language in LANGUAGES:
            table = read_table(ROOT / f"{language}.lproj/Localizable.strings")
            self.assertEqual(set(english), set(table), language)
            for key, value in table.items():
                self.assertEqual(PLACEHOLDER.findall(key), argument_types(value, f"{language}: {key}"), f"{language}: {key}")
                self.assertTrue(value.strip() or not key.strip(), f"{language}: empty value for {key}")
                self.assertIsNone(BIDI_CONTROLS.search(value), f"{language}: direction control in {key}")
                self.assertEqual(Counter(INTENT_PARAMETER.findall(key)), Counter(INTENT_PARAMETER.findall(value)),
                                 f"{language}: intent parameters for {key}")

    def test_shortcuts_metadata_keys(self):
        source = (ROOT / "WQShortcuts.swift").read_text(encoding="utf-8")
        titles = set(re.findall(r'static let title: LocalizedStringResource = "([^"\n]+)"', source))
        literals = re.findall(r'(?:LocalizedStringResource\s*=|IntentDescription\(|(?:title|description|categoryName):)'
                              r'\s*"([^"\n]+)"', source)
        summaries = re.findall(r'Summary\("([^"\n]+)"', source)
        keys = set(literals)
        for summary in summaries:
            keys.add(re.sub(r'\\\(\\\.\$(\w+)\)', r'${\1}', summary))
        self.assertEqual(len(summaries), source.count(": AppIntent {"))
        self.assertEqual(len(titles), len(summaries))
        for language in ("en", *LANGUAGES):
            table = read_table(ROOT / f"{language}.lproj/Localizable.strings")
            self.assertFalse(keys - set(table), f"{language}: {sorted(keys - set(table))}")
            for key in keys:
                for setting in ("Allow Shortcuts to Read Files", "Allow Shortcuts to Change Files", "Allow Deleting"):
                    if setting in key:
                        self.assertIn(table[setting], table[key], f"{language}: Shortcuts setting name in {key}")

    def test_reviewed_backup_and_crash_messages_have_translations(self):
        english = read_table(ROOT / "en.lproj/Localizable.strings")
        first = "The app kept changing its files while they were copied. Close it (swipe it away in the app switcher), wait a moment and try again"
        keys = list(english)
        keys = keys[keys.index(first):keys.index(" (taken while the app was writing)") + 1]
        keys.append("App Groups… (%lu)")
        for language in NEW_LANGUAGES:
            table = read_table(ROOT / f"{language}.lproj/Localizable.strings")
            for key in keys:
                self.assertNotEqual(english[key], table[key], f"{language}: {key}")
                self.assertEqual(key.count("\n"), table[key].count("\n"), f"{language}: {key}")

    def test_strings_used_in_code_are_in_the_tables(self):
        """A text passed to WQLocalized… that is in no table shows in English everywhere.

        The experimental hotd0g route's texts are still changing and are
        English only for now; they are the one allowed exception, so that a
        new untranslated text anywhere else fails here.
        """
        english = set(read_table(ROOT / "en.lproj/Localizable.strings"))
        literal = r'@"((?:[^"\\]|\\.)*)"((?:\s*"(?:[^"\\]|\\.)*")*)'
        call = re.compile(r"WQLocalized(?:Format|Nullable)?\(\s*" + literal)
        continued = re.compile(r'"((?:[^"\\]|\\.)*)"')
        hotdog_only = re.compile(r"hotd0g|worse_query|Siri Shortcuts|FileProvider")
        hotdog_labels = {"Automatic", "Ready", "Access Route", "Choose Folder", "Choose On My iPhone folder",
                         "Local Setup Failed", "%@\n%@"}
        missing = []
        for path in sorted(list(ROOT.glob("*.m")) + list(ROOT.glob("*.h"))):
            source = path.read_text(encoding="utf-8")
            for match in call.finditer(source):
                raw = match.group(1) + "".join(continued.findall(match.group(2)))
                key = json.loads('"' + raw + '"')
                if key in english or hotdog_only.search(key) or key in hotdog_labels:
                    continue
                missing.append(f"{path.name}: {key[:80]}")
        self.assertFalse(missing, "used in code but in no string table:\n" + "\n".join(sorted(set(missing))))

    def test_language_tables_have_identical_keys(self):
        english = read_table(ROOT / "en.lproj/Localizable.strings")
        chinese = read_table(ROOT / "zh-Hans.lproj/Localizable.strings")
        self.assertEqual(set(english), set(chinese))
        self.assertGreater(len(chinese), 600)

    def test_placeholders_are_preserved(self):
        chinese = read_table(ROOT / "zh-Hans.lproj/Localizable.strings")
        for key, value in chinese.items():
            self.assertEqual(PLACEHOLDER.findall(key), PLACEHOLDER.findall(value), key)

    def test_critical_ui_terms_are_translated(self):
        chinese = read_table(ROOT / "zh-Hans.lproj/Localizable.strings")
        expected = {
            "App Data": "应用数据",
            "App Groups": "应用组",
            "Signing problem: no App Group": "签名问题：缺少应用组",
            "Cancel": "取消",
            "OK": "好",
            "Allow Deleting": "允许删除",
            "Show Item Counts": "显示项目数量",
            "Restore Backup…": "还原备份…",
            "Deleting is turned off": "删除功能已关闭",
        }
        for key, value in expected.items():
            self.assertEqual(chinese.get(key), value)

    def test_unused_restore_keys_are_removed(self):
        english = read_table(ROOT / "en.lproj/Localizable.strings")
        chinese = read_table(ROOT / "zh-Hans.lproj/Localizable.strings")
        for key in ("Restore.FileBackup", "Restore.AppBackup"):
            self.assertNotIn(key, english)
            self.assertNotIn(key, chinese)

    def test_plural_suffixes_are_not_localized_as_placeholders(self):
        legacy_keys = {
            "This permanently removes %lu complete backup%@ and everything inside them. It cannot be undone.",
            "Delete Library/Caches and tmp for %lu app%@, plus Crash Logs",
            "Delete Library/Caches and tmp for %lu app%@",
            "%lu container enumeration%@ failed",
            "%lu container%@ had limited access",
            "%lu cache tree measurement%@ was limited",
            "%lu container%@ had no identifier or identity",
            "No %@ container%@ found.",
            "%@ selected in %lu item%@",
            "Created %@. %lu symbolic link%@ or special file%@ were left out.",
            "Extracted %lu file%@ into %@. %lu symbolic link%@ in the ZIP were left out.",
        }
        english = read_table(ROOT / "en.lproj/Localizable.strings")
        self.assertFalse(legacy_keys & set(english))
        for path in ROOT.glob("*.m"):
            source = path.read_text(encoding="utf-8")
            self.assertNotRegex(source, r'\?\s*@""\s*:\s*@"(?:s|es)"', str(path))

    def test_plist_date_and_data_actions_stay_distinct(self):
        # The Add sheet localizes the type key exactly once. A second lookup
        # of the translated "Date" ("Data" in it/pl/pt-BR) would yield the
        # translation of the Data type and collapse the two actions.
        for language in ("it", "pl", "pt-BR"):
            table = read_table(ROOT / f"{language}.lproj/Localizable.strings")
            date_label, data_label = table["Date"], table["Data"]
            self.assertNotEqual(date_label, data_label, language)
            self.assertEqual(table.get(date_label), data_label, f"{language}: double lookup hazard no longer present?")
        source = (ROOT / "WQPlistEditor.m").read_text(encoding="utf-8")
        self.assertIn("wq_alert_action(wqp_type_key(t)", source)
        self.assertNotRegex(source, r"wq_alert_action\(\s*wqp_type_name\(")
        self.assertIn("return WQVerbatim(WQLocalized(wqp_type_key(t)));", source)

    def test_localized_lookup_honors_verbatim(self):
        source = (ROOT / "WQLocalization.m").read_text(encoding="utf-8")
        self.assertRegex(source, r"if \(!key\.length \|\| WQIsVerbatim\(key\)\) return key;")

    def test_bundle_and_build_declare_localizations(self):
        info = plistlib.loads((ROOT / "Info.plist").read_bytes())
        self.assertEqual(set(info["CFBundleLocalizations"]), {"en", *LANGUAGES})
        build = (ROOT / "build.sh").read_text(encoding="utf-8")
        self.assertIn('for lproj in "$ROOT"/*.lproj', build)
        self.assertIn('cp -R "$lproj" "$APP/"', build)


if __name__ == "__main__":
    unittest.main()
