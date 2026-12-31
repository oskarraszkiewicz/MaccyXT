import json
from contextlib import closing
from pathlib import Path
import sqlite3
import tempfile
import unittest

from Scripts.unicode.build_unicode_database import (
    EMOJI_SEARCH_ALIASES,
    GROUP_KEYWORDS,
    SUBGROUP_KEYWORDS,
    TEXT_EMOTICONS,
    apple_emoji_variants,
    build,
    character_fingerprint,
    character_keywords,
    country_flag_code,
    emoji_alias_key,
    emoji_keywords,
    load_character_aliases,
    load_emoji_aliases,
    load_symbol_associations,
    polish_search_terms,
    slug,
)


class UnicodeDatabaseBuildTests(unittest.TestCase):
    def test_typography_aliases_preserve_dash_names_and_add_friendly_terms(self):
        cases = [
            ("—", "em dash", ["emdash", "em-dash", "long dash"]),
            ("–", "en dash", ["endash", "en-dash", "short dash"]),
            ("-", "hyphen-minus", ["dash", "hyphen", "minus"]),
            ("…", "horizontal ellipsis", ["ellipsis", "three periods", "three dots"]),
            ("„", "double low-9 quotation mark", ["polish quotes", "low quotes"]),
            ("\u00a0", "no-break space", ["nbsp", "hard space"]),
        ]
        for value, name, expected in cases:
            with self.subTest(name=name):
                keywords = character_keywords({"v": value, "n": name, "c": f"{ord(value):04X}"})
                for alias in expected:
                    self.assertIn(alias, keywords)
                if name != "no-break space":
                    self.assertIn("punctuation", keywords)
                for localized in ["pauza", "półpauza", "polpauza", "wielokropek",
                                  "cudzysłów", "cudzyslow", "interpunkcja"]:
                    self.assertNotIn(localized, keywords)
                    self.assertNotIn(localized, emoji_keywords({"v": value, "n": name}))

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.source = Path(self.directory.name) / "catalog.json"
        self.destination = Path(self.directory.name) / "catalog.sqlite"

    def write(self, item):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "💚", "n": "green heart", "c": "1F49A", "b": "heart"},
                item,
            ],
            "characters": [{
                "v": "a\u0308", "n": "latin small letter a with diaeresis", "c": "00E4"
            }],
        }), encoding="utf-8")

    def test_transliterations_are_namespaced_normalized_and_exact(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "我", "n": "cjk unified ideograph-6211", "c": "6211"},
                {"v": "握", "n": "cjk unified ideograph-63e1", "c": "63E1"},
                {"v": "Ж", "n": "cyrillic capital letter zhe", "c": "0416"},
            ],
        }), encoding="utf-8")
        self.source.with_name("UnicodeTransliterations.json").write_text(json.dumps({
            "6211": ["WO\u030c", "wo", "wo"],
            "63E1": ["wò", "wo"],
            "0416": ["Ž", "z"],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords FROM characters WHERE category IS NULL ORDER BY position"
            ).fetchall()
        keywords = {value: json.loads(words) for value, words in rows}
        self.assertIn("romanization:wǒ", keywords["我"])
        self.assertIn("romanization:wo", keywords["我"])
        self.assertEqual(keywords["我"].count("romanization:wo"), 1)
        self.assertIn("romanization:wò", keywords["握"])
        self.assertNotIn("romanization:wǒ", keywords["握"])
        self.assertIn("romanization:ž", keywords["Ж"])
        self.assertIn("romanization:z", keywords["Ж"])
        self.assertNotIn("wo", keywords["我"])

    def test_invalid_transliterations_preserve_existing_database(self):
        self.write({"v": "💛", "n": "yellow heart", "c": "1F49B"})
        build(self.source, self.destination)
        original = self.destination.read_bytes()
        resource = self.source.with_name("UnicodeTransliterations.json")
        for invalid in [[], {"6211": "wo"}, {"6211": [42]},
                        {"6211": [""]}, {"not a codepoint": ["wo"]}]:
            with self.subTest(resource=invalid):
                resource.write_text(json.dumps(invalid), encoding="utf-8")
                with self.assertRaises(ValueError):
                    build(self.source, self.destination)
                self.assertEqual(self.destination.read_bytes(), original)

    def test_bundled_transliterations_cover_multiple_supported_scripts(self):
        resource = Path(__file__).resolve().parents[2] / (
            "Maccy/Resources/Unicode/UnicodeTransliterations.json"
        )
        readings = json.loads(resource.read_text(encoding="utf-8"))
        self.assertIn("wǒ", readings["6211"])
        self.assertIn("wo", readings["6211"])
        # Cyrillic, Greek, Arabic, Hebrew, Devanagari, Hiragana, Hangul.
        for codepoint in ["0416", "03B8", "0628", "05D1", "0915", "304B", "AC00"]:
            with self.subTest(codepoint=codepoint):
                self.assertTrue(readings[codepoint])
        self.assertNotIn("0041", readings)
        self.assertNotIn("1F600", readings)

    def test_character_ranges_reject_gaps_overlaps_and_stale_order(self):
        chars = [{"c": "0041", "n": "latin capital letter a"}, {"c": "0042", "n": "latin capital letter b"}]
        path = self.source.with_name("CharacterSearchAliases.json")
        for ranges in [[[1, 1]], [[0, 0]], [[0, 0], [0, 1]], [[0, 2]], [[0, 1]]]:
            path.write_text(json.dumps({
                "schema_version": 1, "fingerprint": character_fingerprint(chars),
                "ranges": [pair + ["letter", "litera"] for pair in ranges],
                "labels": {}, "definitions": {},
            }), encoding="utf-8")
            with self.assertRaises(ValueError):
                load_character_aliases(self.source, chars[::-1] if ranges == [[0, 1]] else chars, 10)

    def test_search_vocabulary_covers_every_character_and_text_face(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))
        chars = catalog["characters"] + TEXT_EMOTICONS
        ranges, labels, meanings = load_character_aliases(source, chars, 0)
        self.assertEqual(len(chars), 159895)
        self.assertEqual(sum(end - start + 1 for start, end, _, _ in ranges), len(chars))
        for start, end, english, polish in ranges:
            self.assertGreaterEqual(len(set(english.split())), 3, start)
            self.assertGreaterEqual(len(set(polish.split())), 3, start)
            self.assertGreaterEqual(len(english.split()) + len(polish.split()), 8, start)
        self.assertEqual(len(meanings), 23270)
        self.assertIn("water", meanings["6C34"].split())
        self.assertIn(("pl", "pierwiastek", next(i for i, c in enumerate(chars) if c["v"] == "√")), labels)

    def test_all_curated_polish_symbols_match_catalog_codepoints(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))
        associations = load_symbol_associations(source)
        self.assertEqual(len(associations), 244)
        entries = {
            " ".join(item["c"].upper().split()): item
            for group in ("emoji", "characters") for item in catalog[group]
        }
        self.assertEqual(set(associations), set(associations).intersection(entries))
        for codepoints, (symbol, keywords) in associations.items():
            with self.subTest(codepoints=codepoints):
                self.assertEqual(entries[codepoints]["v"], symbol)
                self.assertTrue(keywords)
        build(source, self.destination)
        with closing(sqlite3.connect(self.destination)) as database:
            count, distinct, emoji = database.execute(
                "SELECT COUNT(*), COUNT(DISTINCT c.position), COUNT(e.position) "
                "FROM character_aliases a CROSS JOIN characters c "
                "LEFT JOIN localized_emoji e ON e.position = c.position "
                "WHERE c.position BETWEEN a.first_position AND a.last_position"
            ).fetchone()
            self.assertEqual((count, distinct, emoji), (159895, 159895, 0))
            indexed = {
                codepoints: searchable
                for codepoints, searchable in database.execute(
                    "SELECT c.codepoints, l.searchable FROM localized_symbols l "
                    "JOIN characters c ON c.position = l.position"
                )
            }
        self.assertEqual(indexed, {codepoints: " ".join(values[1]) for codepoints, values in associations.items()})

    def test_polish_associations_use_a_separate_localized_index(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [{"v": "☭", "n": "hammer and sickle", "c": "262D"}],
        }), encoding="utf-8")
        self.source.with_name("UnicodeSymbolAssociations.json").write_text(json.dumps({
            "schema_version": 1, "unicode_version": "18.0.0", "language": "pl",
            "symbols": [{
                "symbol": "☭", "codepoints": ["U+262D"], "name_pl": "Sierp i młot",
                "category": "polityka", "associations": ["komunizm", "marksizm-leninizm", "ZSRR"],
            }],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            row = database.execute("SELECT searchable FROM characters WHERE value = '☭'").fetchone()
            localized = database.execute(
                "SELECT searchable FROM localized_symbols WHERE position = 0"
            ).fetchone()
        self.assertNotIn("komunizm", row[0])
        self.assertIn("komunizm", localized[0])
        self.assertIn("marksizm leninizm", localized[0])

    def test_metadata_order_variants_and_permissions(self):
        self.write({"v": "💛", "n": "yellow heart", "c": "1F49B", "b": "heart",
                    "keywords": ["golden"], "popularity": 100})
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords, popularity, has_variants FROM characters ORDER BY position"
            ).fetchall()
            self.assertEqual(rows[1], (
                "💛", '["golden", "yellow_heart", "yellow", "heart", "love", "romance", "affection"]', 100, 1
            ))
            self.assertEqual(rows[0][0], "💚")
            self.assertEqual(rows[0][3], 1)
            character_keywords = json.loads(rows[2][1])
            self.assertIn("latin_small_letter_a_with_diaeresis", character_keywords)
            self.assertIn("lowercase_a_with_diaeresis", character_keywords)
            self.assertIn("u+00e4", character_keywords)
            self.assertIn("0x00e4", character_keywords)
            self.assertEqual(rows[2][2:], (0, 0))
            self.assertEqual(database.execute("PRAGMA user_version").fetchone()[0], 5)
            self.assertEqual(database.execute("PRAGMA quick_check").fetchone()[0], "ok")
            self.assertEqual(database.execute(
                "SELECT count(*) FROM characters WHERE instr(' ' || searchable, ' ' || 'golden') > 0"
            ).fetchone()[0], 1)
        self.assertEqual(self.destination.stat().st_mode & 0o777, 0o644)

    def test_invalid_metadata_does_not_replace_existing_database(self):
        item = {"v": "💛", "n": "yellow heart", "c": "1F49B"}
        self.write(item)
        build(self.source, self.destination)
        original = self.destination.read_bytes()
        for key, value in [
            ("aliases", ""), ("aliases", [42]),
            ("keywords", ""), ("keywords", [42]),
            ("popularity", False), ("popularity", "high")
        ]:
            with self.subTest(key=key, value=value):
                self.write(dict(item, **{key: value}))
                with self.assertRaises(ValueError):
                    build(self.source, self.destination)
                self.assertEqual(self.destination.read_bytes(), original)

    def test_versioned_emoji_get_search_metadata(self):
        self.source.write_text(json.dumps({
            "version": "17.0",
            "emoji": [
                {"v": "😂", "n": "face with tears of joy", "c": "1F602"},
                {"v": "🚗", "n": "automobile", "c": "1F697", "aliases": ["my car"]},
            ],
            "characters": [],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords, popularity, searchable FROM characters ORDER BY position"
            ).fetchall()
        joy_keywords = json.loads(rows[0][1])
        car_keywords = json.loads(rows[1][1])
        self.assertIn("joy", joy_keywords)
        self.assertIn("laughing", joy_keywords)
        self.assertIn("automobile", car_keywords)
        self.assertIn("my car", car_keywords)
        self.assertGreater(rows[0][2], rows[1][2])
        self.assertIn("laughing", rows[0][3])
        self.assertIn("my car", rows[1][3])

    def test_common_symbol_shortcuts_find_emoji_and_unicode_forms(self):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "™️", "n": "trade mark", "c": "2122 FE0F", "b": "trade mark"},
                {"v": "®️", "n": "registered", "c": "00AE FE0F", "b": "registered"},
                {"v": "©️", "n": "copyright", "c": "00A9 FE0F", "b": "copyright"},
            ],
            "characters": [
                {"v": "™", "n": "trade mark sign", "c": "2122"},
                {"v": "®", "n": "registered sign", "c": "00AE"},
                {"v": "©", "n": "copyright sign", "c": "00A9"},
                {"v": "℠", "n": "service mark", "c": "2120"},
                {"v": "℗", "n": "sound recording copyright", "c": "2117"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            def search(term):
                return {
                    row[0] for row in database.execute(
                        "SELECT value FROM characters "
                        "WHERE instr(' ' || searchable, ' ' || ?) > 0",
                        (term,),
                    )
                }

        self.assertEqual(search("tm"), {"™️", "™"})
        self.assertEqual(search("(tm)"), {"™️", "™"})
        self.assertEqual(search("trademark"), {"™️", "™", "®️", "®"})
        self.assertEqual(search("reg"), {"®️", "®"})
        self.assertEqual(search("(r)"), {"®️", "®"})
        self.assertEqual(search("copy"), {"©️", "©", "℗"})
        self.assertEqual(search("(c)"), {"©️", "©"})
        self.assertEqual(search("service mark"), {"℠"})
        self.assertEqual(search("phonogram"), {"℗"})

    def test_religious_emojis_and_unicode_symbols_get_common_search_terms(self):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "☪️", "n": "star and crescent", "c": "262A FE0F", "b": "star and crescent"},
                {"v": "✝️", "n": "latin cross", "c": "271D FE0F", "b": "latin cross"},
                {"v": "🕌", "n": "mosque", "c": "1F54C", "b": "mosque"},
                {"v": "🕋", "n": "kaaba", "c": "1F54B", "b": "kaaba"},
                {"v": "☸️", "n": "wheel of dharma", "c": "2638 FE0F", "b": "wheel of dharma"},
                {"v": "✡️", "n": "star of david", "c": "2721 FE0F", "b": "star of david"},
                {"v": "🕉️", "n": "om", "c": "1F549 FE0F", "b": "om"},
                {"v": "🪯", "n": "khanda", "c": "1FAAF", "b": "khanda"},
                {"v": "🕍", "n": "synagogue", "c": "1F54D", "b": "synagogue"},
                {"v": "⛪", "n": "church", "c": "26EA", "b": "church"},
            ],
            "characters": [
                {"v": "☪", "n": "star and crescent", "c": "262A"},
                {"v": "☦", "n": "orthodox cross", "c": "2626"},
                {"v": "☨", "n": "cross of lorraine", "c": "2628"},
                {"v": "☩", "n": "cross of jerusalem", "c": "2629"},
                {"v": "✝", "n": "latin cross", "c": "271D"},
                {"v": "☸", "n": "wheel of dharma", "c": "2638"},
                {"v": "✡", "n": "star of david", "c": "2721"},
                {"v": "☬", "n": "adi shakti", "c": "262C"},
                {"v": "☯", "n": "yin yang", "c": "262F"},
                {"v": "☥", "n": "ankh", "c": "2625"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            def search(query):
                terms = query.split()
                where = " AND ".join("instr(' ' || searchable, ' ' || ?) > 0" for _ in terms)
                return {
                    row[0] for row in database.execute(
                        f"SELECT value FROM characters WHERE {where}", terms
                    )
                }

            islam = search("islam")
            christianity = search("christianity")
            buddhism = search("buddhism")
            judaism = search("judaism")
            sikhism = search("sikhism")
            related = search("religious symbol")

        self.assertEqual(islam, {"☪️", "☪", "🕌", "🕋"})
        self.assertEqual(christianity, {"✝️", "☦", "☨", "☩", "✝", "⛪"})
        self.assertEqual(buddhism, {"☸️", "☸"})
        self.assertEqual(judaism, {"✡️", "✡", "🕍"})
        self.assertEqual(sikhism, {"🪯", "☬"})
        self.assertTrue({"☪️", "☦", "✝️", "✡", "☸️", "☬"}.issubset(related))

    def test_swastika_and_safety_sign_aliases_are_searchable(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "卍", "n": "cjk ideograph-534d", "c": "534D"},
                {"v": "卐", "n": "cjk ideograph-5350", "c": "5350"},
                {"v": "☠", "n": "skull and crossbones", "c": "2620"},
                {"v": "☡", "n": "caution sign", "c": "2621"},
                {"v": "☢", "n": "radioactive sign", "c": "2622"},
                {"v": "☣", "n": "biohazard sign", "c": "2623"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        expected = {
            "swastika": {"卍", "卐"}, "manji": {"卍", "卐"},
            "buddhist": {"卍", "卐"}, "hindu": {"卍", "卐"}, "jain": {"卍", "卐"},
            "poison": {"☠"}, "pirate": {"☠"}, "warning": {"☡", "☢"}, "radiation": {"☢"},
            "biohazard": {"☣"},
        }
        with sqlite3.connect(self.destination) as database:
            for query, values in expected.items():
                with self.subTest(query=query):
                    terms = query.split()
                    where = " AND ".join("instr(' ' || searchable, ' ' || ?) > 0" for _ in terms)
                    matches = {
                        row[0] for row in database.execute(
                            f"SELECT value FROM characters WHERE {where}", terms
                        )
                    }
                    self.assertEqual(matches, values)

    def test_common_emotion_terms_are_searchable_and_prioritized(self):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "😠", "n": "angry face", "c": "1F620"},
                {"v": "😡", "n": "enraged face", "c": "1F621"},
                {"v": "😤", "n": "face with steam from nose", "c": "1F624"},
                {"v": "🤬", "n": "face with symbols on mouth", "c": "1F92C"},
                {"v": "👿", "n": "angry face with horns", "c": "1F47F"},
                {"v": "🤯", "n": "exploding head", "c": "1F92F"},
                {"v": "😲", "n": "astonished face", "c": "1F632"},
            ],
            "characters": [],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            def search(term):
                return [row[0] for row in database.execute(
                    "SELECT value FROM characters "
                    "WHERE instr(' ' || searchable, ' ' || ?) > 0 "
                    "ORDER BY popularity DESC, position",
                    (term,),
                )]

            self.assertEqual(search("furious"), [
                "(ノಠ益ಠ)ノ彡┻━┻", "ლ(ಠ益ಠლ)", "😠", "😡", "😤", "🤬", "👿"
            ])
            self.assertEqual(search("angry"), [
                "(╯°□°)╯︵ ┻━┻", "(ノಠ益ಠ)ノ彡┻━┻", "ლ(ಠ益ಠლ)",
                "😠", "😡", "😤", "🤬", "👿"
            ])
            self.assertEqual(search("mindblowing"), ["🤯"])
            self.assertEqual(search("mindblow"), ["🤯"])
            self.assertEqual(search("wow"), ["🤯", "😲", "ヽ(°〇°)ﾉ"])

    def test_popular_text_emoticons_are_searchable_as_complete_values(self):
        self.write({"v": "💛", "n": "yellow heart", "c": "1F49B", "b": "heart"})
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, name, category, subgroup, keywords FROM characters "
                "WHERE category = 'Text Emoticons' ORDER BY position"
            ).fetchall()

            def search(term):
                return [row[0] for row in database.execute(
                    "SELECT value FROM characters "
                    "WHERE instr(' ' || searchable, ' ' || ?) > 0 OR value = ? "
                    "ORDER BY popularity DESC, position",
                    (term, term),
                )]

        self.assertEqual(len(rows), len(TEXT_EMOTICONS))
        self.assertEqual(len({row[0] for row in rows}), len(rows))
        self.assertTrue(all(row[2:4] == ("Text Emoticons", "text-faces") for row in rows))
        self.assertIn("( ͡° ͜ʖ ͡°)", search("lenny"))
        self.assertIn("¯\\_(ツ)_/¯", search("shrug"))
        self.assertEqual(search("table flip")[:2], ["(╯°□°)╯︵ ┻━┻", "(ノಠ益ಠ)ノ彡┻━┻"])
        self.assertIn("(⌐■_■)", search("deal with it"))
        for value, name, _, _, encoded_keywords in rows:
            keywords = json.loads(encoded_keywords)
            self.assertTrue(value)
            self.assertTrue(name)
            self.assertIn("text emoticon", keywords)
            self.assertFalse(any(word.startswith(("u+", "0x")) for word in keywords))

    def test_variants_inherit_base_emoji_aliases(self):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "👍", "n": "thumbs up", "c": "1F44D", "b": "thumbs up"},
                {"v": "👍🏽", "n": "thumbs up: medium skin tone", "c": "1F44D 1F3FD", "b": "thumbs up"},
            ],
            "characters": [],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords, popularity FROM characters "
                "WHERE category IS NULL ORDER BY position"
            ).fetchall()
            liked = database.execute(
                "SELECT value FROM characters WHERE instr(' ' || searchable, ' ' || 'like') > 0 "
                "ORDER BY popularity DESC, position"
            ).fetchall()
        self.assertEqual([row[0] for row in rows], ["👍", "👍🏽"])
        self.assertTrue(all("like" in json.loads(row[1]) for row in rows))
        self.assertEqual([row[0] for row in liked], ["👍", "👍🏽"])
        self.assertEqual(rows[0][2], rows[1][2])

    def test_every_bundled_emoji_has_meaningful_unique_aliases(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        emoji = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        for item in emoji:
            with self.subTest(emoji=item["n"]):
                keywords = emoji_keywords(item)
                self.assertIn(slug(item["n"]), keywords)
                self.assertIn(slug(item.get("b") or item["n"]), keywords)
                self.assertEqual(len(keywords), len(set(keywords)))
                self.assertTrue(all(word and word == word.strip().lower() for word in keywords))
                self.assertTrue(set(SUBGROUP_KEYWORDS[item["s"]]).issubset(keywords))

    def test_heart_gesture_love_keywords_are_inherited_without_crossing_names(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        emoji = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        gestures = {
            "heart hands": ("🫶", "heart_hands", "finger_heart"),
            "hand with index finger and thumb crossed": ("🫰", "finger_heart", "heart_hands"),
        }
        expected_keywords = {
            "love", "loving", "affection", "affectionate", "romance", "romantic",
            "adore", "adoration", "love you", "love_you", "i love you", "i_love_you",
            "heart gesture", "heart_gesture",
        }
        found = set()
        for item in emoji:
            if item.get("b") not in gestures:
                continue
            found.add(item["v"])
            with self.subTest(value=item["v"]):
                _, own_alias, other_alias = gestures[item["b"]]
                keywords = emoji_keywords(item)
                self.assertTrue(expected_keywords.issubset(keywords))
                self.assertIn(own_alias, keywords)
                self.assertNotIn(other_alias, keywords)
                self.assertEqual(len(keywords), len(set(keywords)))
        self.assertEqual(found, {
            base + modifier for base, _, _ in gestures.values()
            for modifier in ["", *(chr(value) for value in range(0x1F3FB, 0x1F400))]
        })

    def test_emoji_vocabulary_rejects_missing_stale_or_empty_translations(self):
        source = self.source.with_name("EmojiSearchAliases.json")
        for entries in [{}, {"🐶": {"en": ["dog"], "pl": ["pies"]}},
                        {"🐱": {"en": ["cat"], "pl": []}}]:
            source.write_text(json.dumps({"schema_version": 1, "emoji": entries}), encoding="utf-8")
            with self.assertRaises(ValueError):
                load_emoji_aliases(self.source, [{"v": "🐱"}])

    def test_every_emoji_and_variant_indexes_both_vocabularies(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        emoji = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        entries = load_emoji_aliases(source, emoji)
        self.assertEqual(len(entries), 1914)
        for key, entry in entries.items():
            self.assertGreaterEqual(len(entry["en"]), 3, key)
            self.assertGreaterEqual(len(entry["pl"]), 3, key)
            self.assertGreaterEqual(len(entry["en"]) + len(entry["pl"]), 8, key)
        # Exercise the production builder without re-indexing unrelated Unicode letters.
        self.source.write_text(json.dumps({"emoji": emoji, "characters": []}), encoding="utf-8")
        aliases = source.with_name("EmojiSearchAliases.json")
        self.source.with_name(aliases.name).write_bytes(aliases.read_bytes())
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT c.value, c.searchable, l.searchable FROM characters c "
                "JOIN localized_emoji l USING(position)"
            ).fetchall()
        self.assertEqual({row[0] for row in rows}, {i["v"] for i in emoji + apple_emoji_variants(emoji)})
        for value, english, polish in rows:
            entry = entries[emoji_alias_key(value)]
            self.assertTrue(all(" " + word in " " + english for word in entry["en"]), value)
            self.assertTrue(set(polish_search_terms(entry["pl"])).issubset(polish.split()), value)
        self.assertEqual(emoji_alias_key("🫱🏻‍🫲🏿"), "🤝")
        self.assertEqual(emoji_alias_key("🧑🏽‍❤️‍💋‍🧑🏽"), "💏")
        self.assertEqual(emoji_alias_key("👩🏿‍💻"), "👩‍💻")
        by_value = {value: (en.split(), pl.split()) for value, en, pl in rows}
        self.assertIn("ciemna", by_value["👩🏿‍💻"][1])
        self.assertIn("jasna", by_value["🫱🏻‍🫲🏿"][1])
        self.assertIn("ciemna", by_value["🫱🏻‍🫲🏿"][1])
        self.assertNotIn("lubie", by_value["👎"][1])
        self.assertNotIn("good", by_value["👎"][0])
        self.assertNotIn("soccer", by_value["🏈"][0])
        self.assertNotIn("weather", by_value["🌕"][0])
        self.assertNotIn("video", by_value["💡"][0])

    def test_bundled_apple_variants_and_heart_gesture_search(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))
        build(source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, name, codepoints, category, subgroup, base_name, keywords "
                "FROM characters WHERE category IS NOT NULL AND category != 'Text Emoticons'"
            ).fetchall()

            def search(query):
                terms = query.split()
                conditions = " AND ".join("instr(' ' || searchable, ' ' || ?) > 0" for _ in terms)
                return {row[0] for row in database.execute(
                    f"SELECT value FROM characters WHERE {conditions}", terms
                )}

            self.assertEqual(len(rows), len(catalog["emoji"]) + 69)
            values = {row[0] for row in rows}
            self.assertEqual(len(values), len(rows))
            self.assertTrue({
                "👨‍🤝‍👨", "👩🏽‍🤝‍👨🏽", "🫱‍🫲", "🫱🏻‍🫲🏻", "👪🏽",
                "🧑🏿‍❤️‍💋‍🧑🏿", "🧑🏽‍❤️‍🧑🏽", "👨🏻‍🐰‍👨🏻", "👩🏽‍🫯‍👩🏽",
            }.issubset(values))
            for value, name, codepoints, category, subgroup, base_name, keywords in rows:
                self.assertEqual(codepoints, " ".join(f"{ord(c):04X}" for c in value))
                self.assertTrue(name and category and subgroup and base_name)
                self.assertIn(slug(base_name), json.loads(keywords))
            for query, expected in [
                ("heart hands", "🫶"), ("heart_hands", "🫶"), ("hand heart", "🫶"),
                ("finger heart", "🫰"), ("finger_heart", "🫰"), ("korean heart", "🫰"),
            ]:
                with self.subTest(query=query):
                    matches = search(query)
                    self.assertIn(expected, matches)
                    for modifier in range(0x1F3FB, 0x1F400):
                        self.assertIn(expected + chr(modifier), matches)
            for query in [
                "love", "loving", "affection", "affectionate", "romance", "romantic",
                "adore", "adoration", "love you", "love_you", "i love you", "i_love_you",
                "heart gesture", "heart_gesture",
            ]:
                with self.subTest(query=query):
                    matches = search(query)
                    for base in ["🫶", "🫰"]:
                        for modifier in ["", *(chr(value) for value in range(0x1F3FB, 0x1F400))]:
                            self.assertIn(base + modifier, matches)

    def test_apple_additions_preserve_source_metadata_and_do_not_duplicate_existing_entries(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        emoji = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        original = json.dumps(emoji, ensure_ascii=False)
        additions = apple_emoji_variants(emoji)
        self.assertEqual(len(additions), 69)
        self.assertEqual(len({item["v"] for item in additions}), 69)
        self.assertEqual(apple_emoji_variants(emoji + additions), [])
        self.assertEqual(apple_emoji_variants([]), [])
        self.assertEqual(original, json.dumps(emoji, ensure_ascii=False))
        base_metadata = {item["b"]: (item["g"], item["s"]) for item in emoji}
        for item in additions:
            with self.subTest(value=item["v"]):
                self.assertEqual((item["g"], item["s"]), base_metadata[item["b"]])
                self.assertEqual(item["c"], " ".join(f"{ord(c):04X}" for c in item["v"]))
                self.assertIn(slug(item["b"]), emoji_keywords(item))

        handshake = {
            "v": "🤝", "n": "handshake", "c": "1F91D", "b": "handshake",
            "g": "People & Body", "s": "hands", "aliases": ["custom greeting"],
            "keywords": ["custom agreement"], "popularity": 123,
        }
        inherited = apple_emoji_variants([handshake])
        self.assertEqual([item["v"] for item in inherited], ["🫱‍🫲"])
        self.assertEqual(inherited[0]["aliases"], handshake["aliases"])
        self.assertEqual(inherited[0]["keywords"], handshake["keywords"])
        self.assertEqual(inherited[0]["popularity"], handshake["popularity"])

    def test_everyday_synonyms_and_shortcodes_do_not_reverse_meanings(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        emoji = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        expected = {
            "👈": ["point left", "point_left"], "👉": ["point right", "point_right"],
            "⬅️": ["arrow_left", "previous"], "➡️": ["arrow_right", "next"],
            "🤛": ["fist"], "👊": ["fist bump", "fist_bump"],
            "👋": ["hello", "bye"], "😶": ["speechless"], "😏": ["smirk"],
            "🤢": ["queasy"], "🚙": ["suv"], "⛽": ["petrol"],
        }
        found = set()
        for item in emoji:
            keywords = emoji_keywords(item)
            if item["v"] in expected:
                found.add(item["v"])
                self.assertTrue(set(expected[item["v"]]).issubset(keywords), item["n"])
            if item.get("b") == "thumbs down":
                self.assertNotIn("like", keywords)
                self.assertNotIn("approve", keywords)
                self.assertIn("dislike", keywords)
            if item["n"] == "american football":
                self.assertNotIn("soccer", keywords)
        self.assertEqual(found, set(expected))

    def test_practical_aliases_cover_all_emoji_categories_and_inherit_on_variants(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))["emoji"]
        categories_by_base = {item["b"]: item["g"] for item in catalog}
        self.assertFalse(EMOJI_SEARCH_ALIASES.keys() - categories_by_base.keys())
        self.assertEqual(
            {categories_by_base[name] for name in EMOJI_SEARCH_ALIASES},
            set(categories_by_base.values()),
        )
        for item in catalog:
            base = item["b"]
            if base.endswith(" gesturing no") or base.endswith(" pushing hand"):
                self.assertIn("block", emoji_keywords(item), item["n"])
            elif base.endswith(" gesturing ok") or base in {"warning", "thumbs up"}:
                self.assertNotIn("block", emoji_keywords(item), item["n"])

    def test_alert_and_status_aliases_are_searchable_in_generated_catalog(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        build(source, self.destination)
        expected = {
            "🚨": ["alarm", "alert", "siren", "emergency", "warning", "urgent",
                  "rotating light", "rotating_light", "police_light"],
            "⚠️": ["caution", "danger", "hazard", "attention"],
            "❗": ["important", "attention", "bang"],
            "‼️": ["urgent", "bangbang"],
            "❓": ["help", "confused"],
            "ℹ️": ["info", "details"],
            "🚫": ["forbidden", "not allowed", "not_allowed", "banned", "block", "circle_slash"],
            "⛔": ["stop", "do not enter", "do_not_enter", "block", "access_denied"],
            "🛑": ["halt", "blocked", "block", "roadblock"],
            "🙅🏾‍♀️": ["block", "refusal", "reject", "crossed_arms"],
            "🔔": ["notification", "reminder", "ding"],
            "🔕": ["mute", "muted", "silent", "do_not_disturb"],
            "⏰": ["wake up", "wake_up", "wakeup", "snooze"],
            "⏳": ["waiting", "pending", "loading"],
            "⌛": ["finished", "timeout", "time_is_up"],
            "✅": ["done", "success", "complete"],
            "✔️": ["done", "success", "complete"],
            "❌": ["error", "failed", "cancel", "incorrect"],
        }
        with sqlite3.connect(self.destination) as database:
            for value, aliases in expected.items():
                for alias in aliases:
                    with self.subTest(value=value, alias=alias):
                        matches = {
                            row[0] for row in database.execute(
                                "SELECT value FROM characters "
                                "WHERE instr(' ' || searchable, ' ' || ?) > 0",
                                (alias,),
                            )
                        }
                        self.assertIn(value, matches)
                        self.assertNotIn("😀", matches)
                        self.assertNotIn("🚗", matches)

    def test_political_ideology_aliases_find_hammer_and_sickle(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "☭", "n": "hammer and sickle", "c": "262D"},
                {"v": "🔨", "n": "hammer", "c": "1F528"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            for alias in ("communism", "communist", "socialism", "socialist", "marxism",
                          "marxist", "soviet", "ussr", "communist symbol", "sickle and hammer"):
                with self.subTest(alias=alias):
                    terms = alias.split()
                    where = " AND ".join("instr(' ' || searchable, ' ' || ?) > 0" for _ in terms)
                    matches = {
                        row[0] for row in database.execute(
                            f"SELECT value FROM characters WHERE {where}", terms
                        )
                    }
                    self.assertEqual(matches, {"☭"})

    def test_country_flag_codes_are_searchable_without_aliasing_non_country_flags(self):
        self.source.write_text(json.dumps({
            "emoji": [
                {"v": "🇵🇱", "n": "flag: poland", "c": "1F1F5 1F1F1",
                 "g": "Flags", "s": "country-flag"},
                {"v": "🇬🇧", "n": "flag: united kingdom", "c": "1F1EC 1F1E7",
                 "g": "Flags", "s": "country-flag"},
                {"v": "🏴", "n": "black flag", "c": "1F3F4",
                 "g": "Flags", "s": "flag"},
            ],
            "characters": [],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            def search(term):
                return {
                    row[0] for row in database.execute(
                        "SELECT value FROM characters "
                        "WHERE instr(' ' || searchable, ' ' || ?) > 0", (term,)
                    )
                }
        self.assertIn("🇵🇱", search("pl"))
        self.assertIn("🇬🇧", search("gb"))
        self.assertIn("🇬🇧", search("uk"))
        self.assertNotIn("🏴", search("gb"))

    def test_every_bundled_country_flag_can_be_found_by_its_country_code(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))
        for item in catalog["emoji"]:
            if item.get("g") != "Flags" or item.get("s") != "country-flag":
                continue
            code = country_flag_code(item["v"])
            with self.subTest(flag=item["v"], code=code):
                self.assertIsNotNone(code)
                self.assertIn(code, emoji_keywords(item))

    def test_every_bundled_emoji_has_group_and_subgroup_keywords(self):
        source = Path(__file__).resolve().parents[2] / "Maccy/Resources/Unicode/UnicodeCatalog.json"
        catalog = json.loads(source.read_text(encoding="utf-8"))
        emoji = catalog["emoji"]
        self.assertEqual({item["g"] for item in emoji}, set(GROUP_KEYWORDS))
        self.assertEqual({item["s"] for item in emoji}, set(SUBGROUP_KEYWORDS))
        self.assertTrue(all(SUBGROUP_KEYWORDS.values()))

        build(source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT category, subgroup, keywords FROM characters ORDER BY position LIMIT ?",
                (len(emoji),),
            ).fetchall()
            def search(term):
                return {
                    row[0] for row in database.execute(
                        "SELECT DISTINCT value FROM characters "
                        "WHERE instr(' ' || searchable, ' ' || ?) > 0",
                        (term,),
                    )
                }
            matches = {term: search(term) for term in (
                "veggie", "country", "photography", "weather", "video", "animal", "person", "food",
                "muslim", "christianity", "judaism", "buddhism", "sikhism", "hinduism",
            )}
        self.assertEqual(len(rows), len(emoji))
        for group, subgroup, encoded_keywords in rows:
            keywords = set(json.loads(encoded_keywords))
            expected = set(GROUP_KEYWORDS[group] + SUBGROUP_KEYWORDS[subgroup])
            self.assertTrue(expected.issubset(keywords), f"Missing taxonomy terms for {group}/{subgroup}")
        self.assertIn("🥑", matches["veggie"])
        self.assertIn("🇵🇱", matches["country"])
        self.assertIn("📹", matches["photography"])
        self.assertIn("🐈", matches["animal"])
        self.assertNotIn("🌕", matches["weather"])
        self.assertNotIn("💡", matches["video"])
        self.assertNotIn("🌳", matches["animal"])
        self.assertNotIn("👍", matches["person"])
        self.assertNotIn("☕", matches["food"])
        self.assertTrue({"☪️", "☪", "🕌", "🕋"}.issubset(matches["muslim"]))
        self.assertTrue({"✝️", "✝", "☦", "☨"}.issubset(matches["christianity"]))
        self.assertTrue({"✡️", "✡", "🕍", "🕎"}.issubset(matches["judaism"]))
        self.assertTrue({"☸️", "☸"}.issubset(matches["buddhism"]))
        self.assertTrue({"🪯", "☬"}.issubset(matches["sikhism"]))
        self.assertTrue({"🕉️", "ॐ", "ૐ"}.issubset(matches["hinduism"]))

    def test_characters_get_name_and_codepoint_metadata(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "A", "n": "latin capital letter a", "c": "0041"},
                {"v": "Ж", "n": "cyrillic capital letter zhe", "c": "0416",
                 "aliases": ["Russian Zhe"], "keywords": ["russian"]},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords FROM characters ORDER BY position"
            ).fetchall()
        latin_keywords = json.loads(rows[0][1])
        cyrillic_keywords = json.loads(rows[1][1])
        self.assertIn("latin_capital_letter_a", latin_keywords)
        self.assertIn("uppercase_a", latin_keywords)
        self.assertIn("capital_a", latin_keywords)
        self.assertIn("u+0041", latin_keywords)
        self.assertIn("0x0041", latin_keywords)
        self.assertIn("cyrillic_capital_letter_zhe", cyrillic_keywords)
        self.assertIn("uppercase_zhe", cyrillic_keywords)
        self.assertIn("russian zhe", cyrillic_keywords)
        self.assertIn("russian", cyrillic_keywords)
        self.assertIn("u+0416", cyrillic_keywords)

    def test_all_runic_characters_get_run_aliases(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "ᚠ", "n": "runic letter fehu feoh fe f", "c": "16A0"},
                {"v": "᛬", "n": "runic multiple punctuation", "c": "16EC"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, keywords, searchable FROM characters "
                "WHERE category IS NULL ORDER BY position"
            ).fetchall()
        self.assertTrue(all({"run", "rune", "runes", "runic"}.issubset(json.loads(row[1])) for row in rows))
        for row in rows:
            self.assertTrue(all(f" {alias}" in row[2] for alias in ("run", "rune", "runes", "runic")))

    def test_presentation_variants_are_marked_for_both_entries(self):
        self.source.write_text(json.dumps({
            "emoji": [{"v": "☀️", "n": "sun", "c": "2600 FE0F", "b": "sun"}],
            "characters": [{"v": "☀", "n": "black sun with rays", "c": "2600"}],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, has_variants FROM characters WHERE category IS NULL ORDER BY position"
            ).fetchall()
        self.assertEqual(rows, [("☀️", 1), ("☀", 1)])

    def test_mathematical_styles_are_grouped_with_plain_character(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "A", "n": "latin capital letter a", "c": "0041"},
                {"v": "𝐀", "n": "mathematical bold capital a", "c": "1D400"},
                {"v": "𝒜", "n": "mathematical script capital a", "c": "1D49C"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            self.assertEqual(database.execute(
                "SELECT position, value FROM picker_order ORDER BY ordinal"
            ).fetchall(), [(2, "𝒜")] + [
                (position, item["v"]) for position, item in enumerate(TEXT_EMOTICONS, start=3)
            ])
            rows = database.execute(
                "SELECT value, base_name, has_variants FROM characters "
                "WHERE category IS NULL ORDER BY position"
            ).fetchall()
        self.assertEqual(rows, [
            ("A", "mathematical:A", 1),
            ("𝐀", "mathematical:A", 1),
            ("𝒜", "mathematical:A", 1),
        ])

    def test_non_latin_mathematical_styles_are_grouped_with_plain_character(self):
        self.source.write_text(json.dumps({
            "emoji": [],
            "characters": [
                {"v": "ب", "n": "arabic letter beh", "c": "0628"},
                {"v": "𞸁", "n": "arabic mathematical beh", "c": "1EE01"},
                {"v": "𞹡", "n": "arabic mathematical initial beh", "c": "1EE61"},
            ],
        }), encoding="utf-8")
        build(self.source, self.destination)
        with sqlite3.connect(self.destination) as database:
            rows = database.execute(
                "SELECT value, base_name, has_variants FROM characters "
                "WHERE category IS NULL ORDER BY position"
            ).fetchall()
        self.assertEqual(rows, [
            ("ب", "mathematical:ب", 1),
            ("𞸁", "mathematical:ب", 1),
            ("𞹡", "mathematical:ب", 1),
        ])


if __name__ == "__main__":
    unittest.main()
