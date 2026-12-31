import json
from pathlib import Path
import re
import subprocess
import unittest


FORMAT_ARGUMENT = re.compile(
    r'%(?:\d+\$)?[-+ #0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?'
    r'(?:hh|ll|[hlLzjt])?[@diuoxXfFeEgGcCsSpaA]'
)
NAMED_ARGUMENT = re.compile(r'\{\{[^{}]+\}\}|\$?\{[^{}]+\}|<id>\.json')
# Simple, non-interpolated UI literals. Dynamic keys and Shortcuts summaries
# are not inferred from arbitrary Swift expressions.
UI_LITERAL = re.compile(
    r'\b(?:NSLocalizedString\(|String\(localized:|(?:Text|Button|TextField|Label|Toggle|Picker|'
    r'Menu|ContentUnavailableView|LabeledContent|Section|ProgressView|help|alert|accessibilityLabel|GroupBox)\()'
    r'\s*"([^"\\\n]+)"(?:,\s*table(?:Name)?: "(\w+)")?'
)
ROOT = Path(__file__).resolve().parents[2]


def format_arguments(text):
    # Positional specifiers permit translators to reorder arguments.
    arguments = []
    for index, value in enumerate(FORMAT_ARGUMENT.findall(text.replace('%%', '')), 1):
        position = re.match(r'^%(\d+)\$', value)
        arguments.append((int(position[1]) if position else index, re.sub(r'^%\d+\$', '%', value)))
    return sorted(arguments)


class LocalizationTests(unittest.TestCase):
    def test_format_arguments_track_positions(self):
        self.assertEqual(format_arguments('%@ %d'), format_arguments('%2$d %1$@'))
        self.assertNotEqual(format_arguments('%@ %d'), format_arguments('%d %@'))
        self.assertNotEqual(format_arguments('%d %d'), format_arguments('%1$d %1$d'))

    def test_ui_literals_have_a_source_translation(self):
        tables = {
            path.stem: json.loads(subprocess.check_output(
                ["plutil", "-convert", "json", "-o", "-", str(path)]
            ))
            for path in (ROOT / "Maccy").rglob("en.lproj/*.strings")
        }
        for folder in ("Maccy", "SharedAppleUI"):
            for path in (ROOT / folder).rglob("*.swift"):
                for key, table in UI_LITERAL.findall(path.read_text()):
                    if re.search(r'[a-zA-Z]', key):
                        self.assertIn(key, tables[table or "Localizable"], str(path.relative_to(ROOT)))

    def test_translations_cover_english_and_preserve_arguments(self):
        root = ROOT / "Maccy"
        tables = sorted(root.rglob("*.strings"))
        self.assertTrue(tables)
        values = {}
        for path in tables:
            result = subprocess.run(
                ["plutil", "-convert", "json", "-o", "-", str(path)],
                capture_output=True, text=True, check=True,
            )
            values[path] = json.loads(result.stdout)
            keys = re.findall(r'^\s*("(?:\\.|[^"\\])*")\s*=', path.read_text(), re.MULTILINE)
            self.assertEqual(len(keys), len(set(keys)), f"Duplicate keys: {path}")
        languages = {path.parent.name for path in tables}
        for path, translated in values.items():
            english = values[path.parent.parent / "en.lproj" / path.name]
            with self.subTest(table=str(path.relative_to(root))):
                if path.parent.name == "en.lproj":
                    for language in languages:
                        self.assertIn(path.parent.parent / language / path.name, values.keys())
                self.assertEqual(english.keys(), translated.keys(), "Missing or obsolete translations")
                for key, value in translated.items():
                    self.assertTrue(value.strip(), f"Empty translation: {key}")
                if path.name == "Localizable.strings":
                    self.assertEqual(translated["quick_result_color_picker"], translated["Color Picker"])
                    self.assertNotEqual(translated["onboarding_permission_desktop"],
                                        translated["onboarding_permission_documents"])
                    self.assertNotEqual(translated["Applet Pinned"], translated["Applet Shortcuts"])
                for key, original in english.items():
                    # Individual terms such as "Alias" and format names can be
                    # identical. Longer English UI phrases should not be copied.
                    if path.parent.name != "en.lproj" and len(re.findall(r"[A-Za-z]{2,}", original)) >= 3:
                        self.assertNotEqual(original, translated[key], f"Untranslated phrase: {key}")
                    self.assertEqual(format_arguments(original), format_arguments(translated[key]),
                                     f"Format arguments differ: {key}")
                    self.assertEqual(sorted(NAMED_ARGUMENT.findall(original)),
                                     sorted(NAMED_ARGUMENT.findall(translated[key])),
                                     f"Template or shortcut placeholders differ: {key}")


if __name__ == "__main__":
    unittest.main()
