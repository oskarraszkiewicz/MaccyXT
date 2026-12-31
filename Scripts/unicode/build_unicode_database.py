#!/usr/bin/env python3
"""Build the read-only runtime catalog using only Python's standard library."""

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import tempfile
import unicodedata


# The catalog contains CLDR English names, but CLDR deliberately does not
# provide a popularity score. Keep the small, high-signal part of the ranking
# explicit and use the category as a stable fallback for every other emoji.
# Scores are only used to order search results; browsing keeps catalog order.
POPULAR_EMOJI = {
    "face with tears of joy": 10_000,
    "red heart": 9_950,
    "rolling on the floor laughing": 9_900,
    "smiling face with heart-eyes": 9_850,
    "fire": 9_800,
    "thumbs up": 9_750,
    "pile of poo": 9_700,
    "loudly crying face": 9_650,
    "smiling face with smiling eyes": 9_600,
    "grinning face": 9_550,
    "heart": 9_500,
    "sparkles": 9_450,
    "folded hands": 9_400,
    "party popper": 9_350,
    "clapping hands": 9_300,
    "smiling face with sunglasses": 9_250,
    "winking face": 9_200,
    "crying face": 9_150,
    "angry face": 9_100,
    "enraged face": 9_090,
    "face with steam from nose": 9_080,
    "face with symbols on mouth": 9_070,
    "angry face with horns": 9_060,
    "exploding head": 9_050,
    "astonished face": 9_000,
    "face holding back tears": 8_950,
    "pleading face": 8_900,
    "face screaming in fear": 9_050,
    "thinking face": 9_000,
    "eyes": 8_950,
    "rocket": 8_900,
    "hundred points": 8_850,
    "check mark button": 8_800,
    "cross mark": 8_750,
    "broken heart": 8_700,
    "two hearts": 8_650,
    "blue heart": 8_600,
    "green heart": 8_550,
    "yellow heart": 8_500,
    "purple heart": 8_450,
    "orange heart": 8_400,
    "sparkling heart": 8_350,
    "smiling face": 8_300,
    "smiling face with open hands": 8_250,
    "face blowing a kiss": 8_200,
    "face savoring food": 8_150,
    "hot beverage": 8_100,
    "automobile": 8_050,
    "t-shirt": 8_000,
    "raised hands": 7_950,
    "victory hand": 7_900,
    "ok hand": 7_850,
    "raising hands": 7_800,
    "person shrugging": 7_750,
    "person facepalming": 7_700,
}

GROUP_POPULARITY = {
    "Smileys & Emotion": 600,
    "People & Body": 520,
    "Animals & Nature": 450,
    "Food & Drink": 420,
    "Travel & Places": 380,
    "Activities": 360,
    "Objects": 320,
    "Symbols": 300,
    "Flags": 260,
}

# Broad search terms shared by every item in a family. Mixed families leave
# this empty and rely on their more precise subgroup metadata below.
GROUP_KEYWORDS = {
    "Smileys & Emotion": ["reaction", "emotion", "feeling", "expression"],
    "People & Body": [],
    "Animals & Nature": [],
    "Food & Drink": [],
    "Travel & Places": [],
    "Activities": ["activity"],
    "Objects": ["object", "item"],
    "Symbols": ["symbol", "sign"],
    "Flags": ["flag"],
}

# Useful everyday vocabulary for every CLDR emoji subgroup. Keep this exhaustive
# for the bundled version so new subgroups are reviewed when the catalog updates.
SUBGROUP_KEYWORDS = {
    "face-smiling": ["smile", "smiley", "happy", "positive"],
    "face-affection": ["love", "affection", "romantic"],
    "face-tongue": ["playful", "silly", "joking"],
    "face-hand": ["hand gesture", "expression"],
    "face-neutral-skeptical": ["neutral", "skeptical", "bored", "doubtful"],
    "face-sleepy": ["sleep", "tired", "rest"],
    "face-unwell": ["sick", "ill", "health", "pain"],
    "face-hat": ["hat", "headwear", "costume"],
    "face-glasses": ["eyewear", "glasses"],
    "face-concerned": ["worried", "concerned", "anxious", "sad"],
    "face-negative": ["angry", "upset", "frustrated", "mad"],
    "face-costume": ["character"],
    "cat-face": ["cat", "kitty", "feline"],
    "monkey-face": ["monkey", "see no evil", "hear no evil", "speak no evil"],
    "heart": ["heart", "love", "romance", "affection"],
    "emotion": ["feeling", "reaction", "emotion"],
    "hand-fingers-open": ["hand", "human", "gesture", "open palm"],
    "hand-fingers-partial": ["hand", "human", "gesture", "sign"],
    "hand-single-finger": ["hand", "human", "gesture", "point", "pointing"],
    "hand-fingers-closed": ["hand", "human", "gesture", "fist"],
    "hands": ["hands", "human", "gesture", "two hands"],
    "hand-prop": ["hand", "human", "gesture", "writing"],
    "body-parts": ["body", "anatomy", "health"],
    "person": ["person", "human", "people"],
    "person-gesture": ["person", "human", "people", "gesture"],
    "person-role": ["person", "people", "role"],
    "person-fantasy": ["person", "people", "fantasy", "magic", "mythical"],
    "person-activity": ["person", "people", "activity", "action"],
    "person-sport": ["person", "sport", "sports", "athletics"],
    "person-resting": ["person", "rest", "relax"],
    "family": ["family", "people", "parent", "child", "relationship"],
    "person-symbol": ["person", "people", "silhouette", "profile"],
    "animal-mammal": ["animal", "mammal", "wildlife", "nature"],
    "animal-bird": ["animal", "bird", "wildlife", "nature"],
    "animal-amphibian": ["animal", "amphibian", "wildlife", "nature"],
    "animal-reptile": ["animal", "reptile", "wildlife", "nature"],
    "animal-marine": ["animal", "sea life", "ocean", "marine", "wildlife", "nature"],
    "animal-bug": ["animal", "creature", "small creature", "nature"],
    "plant-flower": ["plant", "flower", "blossom", "nature"],
    "plant-other": ["plant", "nature", "garden", "greenery"],
    "food-fruit": ["food", "fruit", "produce", "eat"],
    "food-vegetable": ["food", "vegetable", "veggie", "produce", "eat"],
    "food-prepared": ["food", "meal", "dish", "eat", "cooking"],
    "food-asian": ["food", "meal", "asian food", "cuisine", "eat"],
    "food-sweet": ["food", "dessert", "sweet", "candy", "treat"],
    "drink": ["drink", "beverage", "thirsty"],
    "dishware": ["dish", "utensil", "tableware", "kitchen"],
    "place-map": ["map", "globe", "world", "location", "geography"],
    "place-geographic": ["landscape", "land", "nature", "geography", "outdoors"],
    "place-building": ["building", "architecture", "city", "place"],
    "place-religious": ["religion", "worship", "faith", "temple"],
    "place-other": ["place", "location"],
    "transport-ground": ["ground transport", "traffic"],
    "transport-water": ["water", "marine", "navigation"],
    "transport-air": ["air and space transport", "travel"],
    "hotel": ["hotel", "luggage", "travel", "stay"],
    "time": ["time", "clock", "hour"],
    "sky & weather": ["sky"],
    "event": ["event", "holiday", "celebration", "party"],
    "award-medal": ["award", "medal", "prize", "winner"],
    "sport": ["sport", "sports", "game", "play"],
    "game": ["game", "toy", "play"],
    "arts & crafts": ["art", "craft", "creative", "hobby"],
    "clothing": ["clothing", "clothes", "wear", "fashion"],
    "sound": ["sound", "audio", "volume"],
    "music": ["music", "sound", "audio"],
    "musical-instrument": ["music", "instrument", "musician", "play"],
    "phone": ["phone", "telephone", "call", "mobile"],
    "computer": ["computer", "technology", "device", "electronics"],
    "light & video": ["visual"],
    "book-paper": ["book", "paper", "reading", "document"],
    "money": ["money", "cash", "currency", "payment"],
    "mail": ["mail", "envelope", "letter", "message"],
    "writing": ["writing", "write", "writing tool"],
    "office": ["office", "work", "business", "file"],
    "lock": ["lock", "key", "security", "privacy"],
    "tool": ["tool", "repair", "build", "hardware"],
    "science": ["science", "lab", "experiment", "research"],
    "medical": ["medical", "health", "medicine", "hospital"],
    "household": ["home", "household", "furniture", "living"],
    "other-object": ["object", "item"],
    "transport-sign": ["sign", "public service", "facility"],
    "warning": ["warning", "caution", "danger", "alert"],
    "arrow": ["arrow", "direction", "navigation"],
    "religion": ["religion", "faith", "worship"],
    "zodiac": ["zodiac", "astrology", "horoscope", "sign"],
    "av-symbol": ["media", "audio", "video", "playback", "control"],
    "gender": ["gender", "identity", "symbol"],
    "math": ["math", "mathematics", "arithmetic", "calculate"],
    "punctuation": ["punctuation", "exclamation", "question", "mark"],
    "currency": ["currency", "money", "exchange"],
    "other-symbol": ["symbol", "sign", "emblem"],
    "keycap": ["keycap", "number", "button", "key"],
    "alphanum": ["letter", "number", "input", "keyboard"],
    "geometric": ["shape", "color", "colour"],
    "flag": ["flag", "country", "nation"],
    "country-flag": ["flag", "country", "nation", "national flag"],
    "subdivision-flag": ["flag", "region", "country", "nation"],
}

HEART_GESTURE_ALIASES = (
    "love", "loving", "affection", "affectionate", "romance", "romantic",
    "adore", "adoration", "love you", "i love you", "heart gesture",
)

# These are the short names people commonly type instead of the CLDR name.
# The generated name slug and all name/subgroup words below cover every other
# emoji, so this map only needs to contain genuinely useful synonyms.
COMMON_ALIASES = {
    "grinning face": ["grin", "smile", "happy", "joyful", "glad"],
    "grinning face with big eyes": ["smile", "happy", "excited"],
    "grinning face with smiling eyes": ["smile", "happy", "joyful"],
    "beaming face with smiling eyes": ["smile", "happy", "excited"],
    "grinning face with sweat": ["nervous", "awkward", "phew", "nervous laugh"],
    "grinning squinting face": ["laughing", "satisfied", "lol", "haha"],
    "rolling on the floor laughing": ["rofl", "laugh", "laughing", "lol", "haha"],
    "face with tears of joy": ["joy", "laugh", "laughing", "lol", "laugh cry", "funny", "haha"],
    "slightly smiling face": ["smile", "happy", "content"],
    "upside-down face": ["sarcasm", "silly"],
    "smiling face with smiling eyes": ["blush", "happy", "warm", "content"],
    "smiling face with halo": ["angel"],
    "smiling face with hearts": ["love", "in love", "affectionate"],
    "smiling face with heart-eyes": ["love", "crush", "adore", "lovestruck"],
    "face with heart-eyes": ["love", "crush", "adore", "lovestruck"],
    "face blowing a kiss": ["kiss", "love"],
    "kissing face": ["kiss"],
    "kissing face with smiling eyes": ["kiss"],
    "kissing face with closed eyes": ["kiss"],
    "face savoring food": ["yum", "delicious"],
    "squinting face with tongue": ["tongue", "playful"],
    "money-mouth face": ["money", "rich", "dollar"],
    "smiling face with sunglasses": ["cool", "chill", "awesome"],
    "winking face": ["wink", "flirty", "flirt"],
    "face with rolling eyes": ["eyeroll", "eye roll", "whatever", "annoyed", "frustrated"],
    "thinking face": ["think", "hmm", "considering", "unsure"],
    "neutral face": ["meh"],
    "expressionless face": ["blank", "deadpan", "unimpressed", "meh"],
    "face without mouth": ["speechless", "silent", "no words"],
    "zipper-mouth face": ["zip it", "quiet", "secret", "silent"],
    "face with raised eyebrow": ["suspicious", "doubt", "skeptical", "really"],
    "smirking face": ["smirk", "smug", "flirty"],
    "unamused face": ["unimpressed", "annoyed", "bored", "meh"],
    "grimacing face": ["awkward", "cringe", "nervous"],
    "face exhaling": ["sigh", "relief", "exhausted"],
    "lying face": ["liar", "lie", "pinocchio"],
    "shaking face": ["shook", "shock", "earthquake"],
    "head shaking horizontally": ["no", "disagree", "nope"],
    "head shaking vertically": ["yes", "agree", "nod"],
    "saluting face": ["salute", "respect", "yes sir"],
    "face with hand over mouth": ["oops", "gasp", "giggle"],
    "face with peeking eye": ["peek", "peeking", "embarrassed"],
    "shushing face": ["shh", "quiet", "silence"],
    "melting face": ["melt", "heat", "embarrassed"],
    "dotted line face": ["invisible", "hide", "disappear"],
    "confused face": ["confused", "huh", "puzzled", "unsure"],
    "astonished face": ["wow", "surprised", "shocked", "amazed"],
    "exploding head": ["mindblowing", "mindblown", "mind blowing", "mind blown", "shocked", "amazed", "wow"],
    "face with open mouth": ["surprised", "shocked", "wow"],
    "fearful face": ["scared", "afraid", "frightened"],
    "face screaming in fear": ["scream", "horror", "terrified", "panic", "scared"],
    "flushed face": ["embarrassed", "blush", "shy"],
    "disappointed face": ["disappointed", "sad", "let down"],
    "weary face": ["exhausted", "tired", "fed up"],
    "yawning face": ["yawn", "bored", "sleepy"],
    "drooling face": ["drool", "hungry", "want"],
    "face with medical mask": ["mask", "sick", "ill"],
    "face with thermometer": ["fever", "sick", "ill"],
    "face with head-bandage": ["injured", "injury", "hurt"],
    "nauseated face": ["nausea", "queasy", "sick"],
    "face vomiting": ["vomit", "puke", "sick"],
    "sneezing face": ["sneeze", "allergy", "cold"],
    "hot face": ["overheated", "sweating", "heat"],
    "cold face": ["freezing", "frozen", "winter"],
    "woozy face": ["dizzy", "drunk", "tipsy"],
    "face with crossed-out eyes": ["dizzy", "knocked out", "faint"],
    "nerd face": ["nerd", "geek", "smart"],
    "face with monocle": ["inspect", "curious", "fancy"],
    "partying face": ["party", "celebrate", "birthday"],
    "crying face": ["sad", "tear", "upset", "teary"],
    "loudly crying face": ["cry", "sob", "sobbing", "sad", "devastated"],
    "face holding back tears": ["emotional", "moved", "touched", "grateful", "proud", "teary"],
    "pleading face": ["please", "beg", "begging", "puppy eyes", "hopeful"],
    "angry face": ["mad", "anger", "furious", "rage", "enraged", "annoyed", "irritated"],
    "enraged face": ["angry", "furious", "mad", "rage", "irritated"],
    "face with symbols on mouth": [
        "cursing", "swearing", "curse", "profanity", "swear words", "angry", "furious"
    ],
    "angry face with horns": ["devil", "evil", "angry", "furious", "mad"],
    "face with steam from nose": ["angry", "furious", "frustrated", "determined", "triumphant"],
    "pouting cat": ["grumpy", "annoyed", "angry", "mad"],
    "anger symbol": ["angry", "rage", "frustrated"],
    "pile of poo": ["poop", "shit", "hankey"],
    "thumbs up": ["like", "approve", "yes", "+1"],
    "thumbs down": ["dislike", "no", "-1"],
    "backhand index pointing left": ["point left", "point_left", "left hand", "this way"],
    "backhand index pointing right": ["point right", "point_right", "right hand", "this way"],
    "backhand index pointing up": ["point up", "point_up", "above"],
    "backhand index pointing down": ["point down", "point_down", "below"],
    "index pointing at the viewer": ["you", "point at you", "pointing forward"],
    "left arrow": ["arrow left", "arrow_left", "back", "previous"],
    "right arrow": ["arrow right", "arrow_right", "next", "forward"],
    "up arrow": ["arrow up", "arrow_up", "above"],
    "down arrow": ["arrow down", "arrow_down", "below"],
    "left-right arrow": ["left right", "horizontal", "both directions"],
    "up-down arrow": ["up down", "vertical", "both directions"],
    "waving hand": ["wave", "hello", "hi", "bye", "goodbye"],
    "oncoming fist": ["fist bump", "punch", "brofist"],
    "handshake": ["agreement", "deal", "greeting"],
    "heart hands": [
        *HEART_GESTURE_ALIASES, "hand heart", "hands heart", "heart-shaped hands",
    ],
    "hand with index finger and thumb crossed": [
        *HEART_GESTURE_ALIASES, "finger heart", "korean heart", "kpop heart",
    ],
    "folded hands": ["pray", "please", "thanks"],
    "clapping hands": ["applause"],
    "raising hands": ["hooray", "celebrate"],
    "victory hand": ["peace"],
    "ok hand": ["okay", "approve"],
    "call me hand": ["call"],
    "person shrugging": ["shrug"],
    "person facepalming": ["facepalm"],
    "red heart": ["love"],
    "orange heart": ["love"],
    "yellow heart": ["golden", "love"],
    "green heart": ["love"],
    "blue heart": ["love"],
    "purple heart": ["love"],
    "brown heart": ["love"],
    "black heart": ["love"],
    "white heart": ["love"],
    "pink heart": ["love"],
    "broken heart": ["heartbreak", "heartbroken", "love"],
    "two hearts": ["love"],
    "heart with arrow": ["cupid", "love"],
    "sparkling heart": ["love"],
    "fire": ["lit", "hot", "awesome", "cool"],
    "party popper": ["party", "celebrate", "celebration"],
    "hundred points": ["100", "perfect"],
    "check mark button": ["check", "yes", "approved", "done", "success", "complete"],
    "check mark": ["check", "yes", "approved", "done", "success", "complete"],
    "cross mark": ["x", "no", "error", "failed", "cancel", "incorrect"],
    "police car light": [
        "alarm", "alert", "siren", "emergency", "warning", "beacon", "urgent",
        "rotating light", "police light",
    ],
    "warning": ["alert", "attention", "caution", "danger", "hazard"],
    "exclamation mark": ["important", "attention", "alert", "bang"],
    "red exclamation mark": ["important", "attention", "alert", "bang"],
    "double exclamation mark": ["important", "attention", "urgent", "bangbang"],
    "question mark": ["question", "help", "confused"],
    "red question mark": ["question", "help", "confused"],
    "information": ["info", "help", "details"],
    "prohibited": ["forbidden", "not allowed", "banned", "no entry sign"],
    "no entry": ["stop", "do not enter", "forbidden"],
    "stop sign": ["halt", "blocked"],
    "bell": ["notification", "notifications", "alert", "reminder", "ding"],
    "bell with slash": ["mute", "muted", "silent", "notifications off", "do not disturb"],
    "alarm clock": ["wake up", "wakeup", "reminder", "snooze"],
    "hourglass not done": ["waiting", "pending", "loading", "time running out"],
    "hourglass done": ["finished", "timeout", "time is up"],
    "rocket": ["launch", "startup"],
    "automobile": ["car"],
    "t-shirt": ["shirt"],
    "hot beverage": ["coffee", "tea"],
    "sport utility vehicle": ["suv", "car"],
    "articulated lorry": ["truck", "semi", "lorry"],
    "locomotive": ["train", "steam train"],
    "metro": ["subway", "underground", "train"],
    "fuel pump": ["gas", "gasoline", "petrol", "fuel"],
    "desktop computer": ["desktop", "pc"],
    "laptop": ["notebook", "computer", "pc"],
    "mobile phone": ["smartphone", "cellphone", "cell phone"],
    "electric light bulb": ["idea", "bulb", "light"],
    "light bulb": ["idea", "bulb", "light"],
    "e-mail": ["email", "mail", "message"],
    "magnifying glass tilted left": ["search", "magnifier", "zoom"],
    "magnifying glass tilted right": ["search", "magnifier", "zoom"],
    "trade mark": ["tm", "(tm)", "trademark", "trade mark symbol", "trademark symbol"],
    "registered": ["reg", "(r)", "registered trademark", "registered symbol"],
    "copyright": ["copy", "(c)", "copyright symbol"],
}

# Everyday names, reactions and uses that aren't obvious from the CLDR name.
# Keep these separate from popularity so adding vocabulary doesn't reorder
# existing matches. Use an exact base name, not a broad category tag.
EMOJI_SEARCH_ALIASES = {
    # Smileys & Emotion
    "upside-down face": ["ironic", "passive aggressive"],
    "face with spiral eyes": ["dizzy", "disoriented", "hypnotized", "overwhelmed"],
    "grimacing face": ["yikes", "secondhand embarrassment"],
    "unamused face": ["side eye"],
    "face exhaling": ["phew"],
    "ghost": ["ghosting"],
    "face in clouds": ["brain fog", "spaced out", "daydreaming"],
    "face with diagonal mouth": ["ambivalent", "not sure", "mixed feelings"],
    "face with bags under eyes": ["burnout", "sleep deprived", "insomnia", "exhausted"],
    "disguised face": ["incognito", "disguise", "undercover"],
    "shushing face": ["hush", "keep quiet"],
    "face with peeking eye": ["can't look", "peekaboo"],
    "smiling face with tear": ["bittersweet", "happy tears"],
    "head shaking horizontally": ["refuse", "refusal", "shake head"],
    "head shaking vertically": ["approval", "yes please"],
    "see-no-evil monkey": ["cover eyes", "can't watch"],
    "hear-no-evil monkey": ["cover ears"],
    "speak-no-evil monkey": ["cover mouth", "keep secret"],
    "mending heart": ["healing", "recovery", "get well"],
    "heart on fire": ["passion", "desire"],
    "collision": ["impact", "boom", "comic explosion"],
    "speech balloon": ["chat", "comment", "reply", "speech bubble"],
    "thought balloon": ["daydream", "thought bubble"],

    # People & Body. Person gestures also cover their gendered variants.
    "person gesturing no": [
        "block", "stop", "reject", "refuse", "refusal", "deny", "denial",
        "disapprove", "nope", "not allowed", "crossed arms",
    ],
    "person gesturing ok": ["approval", "all good", "go ahead"],
    "person bowing": ["apology", "sorry", "gratitude", "respect"],
    "person raising hand": ["volunteer", "pick me", "raise a question"],
    "person shrugging": ["idk", "dunno", "beats me", "who knows"],
    "person facepalming": ["face palm", "embarrassment", "oh no", "facepalm"],
    "person tipping hand": ["sassy", "sass", "here you go"],
    "raised hand": ["halt", "stop", "stop hand", "high five"],
    "leftwards pushing hand": ["block", "push away", "stop hand", "high five"],
    "rightwards pushing hand": ["block", "push away", "stop hand", "high five"],
    "thumbs down": ["reject", "disapprove", "negative feedback", "vote down"],
    "thumbs up": ["approval", "positive feedback", "vote up"],
    "folded hands": ["thank you", "gratitude", "prayer"],
    "clapping hands": ["bravo", "well done", "congrats"],
    "palms up together": ["cupped hands", "offering", "supplication"],
    "crossed fingers": ["good luck", "wish me luck", "hope"],
    "pinched fingers": ["italian gesture", "what do you mean", "chef's kiss", "chef’s kiss"],
    "left-facing fist": ["fist bump"],
    "right-facing fist": ["fist bump"],
    "pinching hand": ["tiny", "small amount", "a little"],
    "people hugging": ["hug", "cuddle", "comfort", "support"],
    "bust in silhouette": ["user profile", "avatar", "account"],
    "busts in silhouette": ["users", "contacts", "group profile"],

    # Animals & Nature
    "dove": ["peace dove", "olive branch"],
    "eagle": ["bird of prey", "raptor"],
    "raccoon": ["trash panda"],
    "sloth": ["slowpoke"],
    "otter": ["sea otter", "river otter"],
    "guide dog": ["service animal", "seeing eye dog", "assistance dog"],
    "service dog": ["service animal", "assistance dog", "working dog"],
    "paw prints": ["pawprint", "animal tracks"],
    "honeybee": ["honey bee", "pollinator"],
    "lady beetle": ["ladybug", "ladybird"],
    "four leaf clover": ["lucky charm", "good luck"],
    "seedling": ["sprout", "grow", "new growth", "sapling"],
    "deciduous tree": ["broadleaf"],
    "evergreen tree": ["conifer", "pine tree", "fir tree"],

    # Food & Drink
    "tangerine": ["mandarin", "clementine", "orange fruit"],
    "kiwi fruit": ["kiwifruit"],
    "bell pepper": ["capsicum", "sweet pepper"],
    "hot pepper": ["chili", "chilli", "spicy"],
    "peanuts": ["groundnut"],
    "bread": ["toast", "loaf"],
    "shallow pan of food": ["paella", "skillet"],
    "pot of food": ["stew", "casserole"],
    "steaming bowl": ["ramen", "noodles", "noodle soup"],
    "spaghetti": ["copypasta"],
    "bubble tea": ["boba"],
    "birthday cake": ["birthday party", "blow out candles"],
    "clinking glasses": ["cheers", "celebratory toast", "champagne"],
    "clinking beer mugs": ["cheers", "prost", "pints"],
    "glass of milk": ["dairy"],
    "tumbler glass": ["whiskey", "whisky", "rocks glass"],
    "cup with straw": ["soda", "soft drink", "takeout drink"],
    "mate": ["yerba mate", "chimarrão"],

    # Travel & Places
    "stop sign": ["block", "roadblock", "octagon"],
    "construction": ["roadwork", "under construction", "barricade", "work in progress"],
    "alarm clock": ["deadline"],
    "hourglass not done": ["buffering"],
    "ring buoy": ["life ring"],
    "brick": ["building block", "brickwork", "masonry"],
    "round pushpin": ["map marker", "map pin", "location pin", "gps"],
    "house": ["home", "residence"],
    "house with garden": ["home", "backyard"],
    "office building": ["workplace", "headquarters"],
    "convenience store": ["corner shop", "minimart"],
    "national park": ["nature reserve", "wilderness"],
    "beach with umbrella": ["vacation", "seaside", "sunbathing"],
    "sailboat": ["sail", "yacht"],
    "airplane departure": ["takeoff", "departures"],
    "airplane arrival": ["landing", "arrivals"],
    "luggage": ["suitcase", "baggage"],
    "cloud with lightning and rain": ["thunderstorm", "stormy"],
    "fog": ["mist", "low visibility"],
    "tornado": ["twister", "funnel cloud"],
    "ringed planet": ["saturn", "planet rings"],

    # Activities
    "confetti ball": ["congratulations", "confetti", "festivities"],
    "party popper": ["congratulations", "congrats", "confetti"],
    "wrapped gift": ["gift box", "surprise", "present"],
    "trophy": ["champion", "first place", "victory"],
    "1st place medal": ["gold medal", "first place"],
    "2nd place medal": ["silver medal", "second place"],
    "3rd place medal": ["bronze medal", "third place"],
    "soccer ball": ["association football"],
    "flying disc": ["frisbee", "disc golf"],
    "bullseye": ["direct hit", "goal", "accuracy", "dartboard"],
    "game die": ["dice", "roll dice", "random"],
    "puzzle piece": ["jigsaw"],
    "video game": ["controller", "gaming", "gamepad", "console"],
    "artist palette": ["paint", "painting", "color palette"],
    "thread": ["sewing", "spool", "stitching"],
    "yarn": ["knitting", "crochet", "wool"],

    # Objects
    "muted speaker": ["mute", "sound off", "no audio", "silence"],
    "studio microphone": ["podcast", "voiceover", "broadcast"],
    "headphone": ["headphones", "earphones", "headset", "listening"],
    "electric plug": ["power cable", "plug in", "socket"],
    "low battery": ["battery low", "needs charging", "nearly empty"],
    "satellite antenna": ["satellite dish", "signal", "reception"],
    "inbox tray": ["incoming mail", "received", "download"],
    "outbox tray": ["outgoing mail", "send", "upload"],
    "link": ["hyperlink", "url", "chain link"],
    "paperclip": ["attachment", "attach file"],
    "pushpin": ["pin", "thumbtack", "pinned"],
    "wastebasket": ["trash", "garbage", "bin", "delete"],
    "open file folder": ["directory", "open folder"],
    "floppy disk": ["save", "save file", "diskette"],
    "gear": ["settings", "preferences", "configuration", "cogwheel"],
    "locked": ["private", "secure", "padlock", "restricted"],
    "unlocked": ["unlock", "open padlock"],
    "fire extinguisher": ["fire safety", "put out fire"],
    "adhesive bandage": ["band aid", "plaster", "first aid"],
    "pill": ["tablet", "capsule", "medication"],
    "crutch": ["walking aid", "mobility aid"],
    "safety pin": ["fastener", "fasten"],

    # Symbols
    "prohibited": ["block", "ban", "deny", "restricted", "disallowed", "circle slash"],
    "no entry": ["block", "access denied", "entry forbidden", "do not enter"],
    "cross mark": ["reject", "rejected", "dismiss", "close", "red x", "wrong"],
    "cross mark button": ["reject", "clear", "dismiss", "x button"],
    "check mark": ["tick", "verified", "confirmed"],
    "check mark button": ["green tick", "verified", "confirmed"],
    "check box with check": ["checkbox", "checked box"],
    "recycling symbol": ["recycle", "recyclable", "sustainability"],
    "wheelchair symbol": ["accessibility", "accessible", "wheelchair access"],
    "restroom": ["bathroom", "washroom", "toilets", "wc"],
    "antenna bars": ["cell signal", "signal strength", "reception"],
    "wireless": ["wifi", "wi-fi", "network connection"],
    "play button": ["start playback", "resume playback"],
    "repeat button": ["loop", "repeat all"],
    "shuffle tracks button": ["shuffle", "random playback"],
    "counterclockwise arrows button": ["refresh", "reload", "resync"],
    "right arrow curving left": ["undo", "back arrow"],
    "left arrow curving right": ["redo", "return arrow"],
    "black large square": ["black box"],
    "white large square": ["white box"],

    # Flags
    "chequered flag": ["checkered flag", "finish line", "race flag"],
    "white flag": ["surrender", "give up", "truce"],
    "triangular flag": ["red flag", "warning flag"],
    "rainbow flag": ["lgbt", "lgbtq", "pride flag", "queer pride"],
    "transgender flag": ["trans flag", "trans pride", "transgender pride"],
    "pirate flag": ["jolly roger", "skull flag"],
    "flag: poland": ["polish flag"],
    "flag: united kingdom": ["union jack", "union flag", "british flag"],
    "flag: united states": ["stars and stripes", "american flag", "usa"],
}

SYMBOL_ALIASES = {
    "em dash": ["emdash", "em-dash", "long dash"],
    "en dash": ["endash", "en-dash", "short dash"],
    "horizontal bar": ["quotation dash", "dialogue dash"],
    "hyphen-minus": ["hyphen", "dash", "minus"],
    "hyphen": ["dash"],
    "non-breaking hyphen": ["nonbreaking hyphen", "nbhy"],
    "minus sign": ["minus", "math minus"],
    "horizontal ellipsis": ["ellipsis", "three dots", "three periods"],
    "left double quotation mark": ["smart quotes", "curly quotes", "opening quotes"],
    "right double quotation mark": ["smart quotes", "curly quotes", "closing quotes"],
    "double low-9 quotation mark": ["polish quotes", "low quotes"],
    "left single quotation mark": ["smart quotes", "curly quotes", "opening single quote"],
    "right single quotation mark": ["smart quotes", "curly quotes", "apostrophe"],
    "left-pointing double angle quotation mark": ["guillemet", "guillemets", "french quotes"],
    "right-pointing double angle quotation mark": ["guillemet", "guillemets", "french quotes"],
    "no-break space": ["nbsp", "nonbreaking space", "non-breaking space", "hard space"],
    "narrow no-break space": ["nnbsp", "narrow nonbreaking space"],
    "zero width space": ["zwsp", "zero-width space"],
    "bullet": ["bullet point", "list dot"],
    "middle dot": ["interpunct", "centered dot"],
    "multiplication sign": ["multiply", "times"],
    "division sign": ["divide", "division"],
    "almost equal to": ["approximately", "approx", "approximate"],
    "not equal to": ["not equal", "unequal"],
    "trade mark": ["tm", "(tm)", "trademark", "trade mark symbol", "trademark symbol"],
    "trade mark sign": ["tm", "(tm)", "trademark", "trade mark symbol", "trademark symbol"],
    "registered": ["reg", "(r)", "registered trademark", "registered symbol"],
    "registered sign": ["reg", "(r)", "registered trademark", "registered symbol"],
    "copyright": ["copy", "(c)", "copyright symbol"],
    "copyright sign": ["copy", "(c)", "copyright symbol"],
    "service mark": ["service mark symbol"],
    "sound recording copyright": ["phonogram", "recording copyright", "record label copyright"],
    "star and crescent": [
        "crescent", "crescent moon", "moon and star", "star crescent", "islam", "islamic",
        "muslim", "religious symbol",
    ],
    "orthodox cross": [
        "orthodox", "eastern orthodox", "christian", "christianity", "christian cross", "cross",
        "religious symbol",
    ],
    "latin cross": [
        "christian", "christianity", "christian cross", "cross", "church", "jesus", "religious symbol",
    ],
    "cross of lorraine": [
        "lorraine cross", "double cross", "christian", "christianity", "cross", "religious symbol",
    ],
    "cross of jerusalem": [
        "jerusalem cross", "crusader cross", "christian", "christianity", "cross", "religious symbol",
    ],
    "star of david": [
        "david star", "six pointed star", "jewish", "judaism", "jewish symbol", "religious symbol",
    ],
    "menorah": ["jewish", "judaism", "hanukkah", "hanukah", "hanukkiah", "religious symbol"],
    "wheel of dharma": [
        "dharma", "buddhist", "buddhism", "buddha", "eightfold path", "religious symbol",
    ],
    "om": ["aum", "hindu", "hinduism", "hindu symbol", "sacred sound", "religious symbol"],
    "devanagari om": ["om", "aum", "hindu", "hinduism", "hindu symbol", "religious symbol"],
    "gujarati om": ["om", "aum", "hindu", "hinduism", "hindu symbol", "religious symbol"],
    "tamil om": ["om", "aum", "hindu", "hinduism", "hindu symbol", "religious symbol"],
    "tibetan syllable om": ["om", "aum", "buddhist", "buddhism", "religious symbol"],
    "khanda": ["sikh", "sikhism", "sikh symbol", "religious symbol"],
    "adi shakti": ["sikh", "sikhism", "sikh symbol", "religious symbol"],
    "yin yang": ["yin-yang", "taoism", "daoism", "taoist", "balance", "duality", "religious symbol"],
    "peace symbol": ["peace", "anti-war", "pacifism", "peace sign"],
    "dotted six-pointed star": ["hexagram", "six pointed star", "six-pointed star"],
    "ankh": ["egyptian", "ancient egypt", "life", "eternal life", "religious symbol"],
    "church": ["christian", "christianity", "christian church", "worship", "place of worship"],
    "mosque": ["muslim", "islam", "islamic", "worship", "place of worship"],
    "kaaba": ["muslim", "islam", "islamic", "mecca", "hajj", "pilgrimage", "worship"],
    "hindu temple": ["hindu", "hinduism", "temple", "worship", "place of worship"],
    "synagogue": ["jewish", "judaism", "worship", "place of worship"],
    "shinto shrine": ["shinto", "shintoism", "japanese religion", "worship", "place of worship"],
    "place of worship": ["worship", "religious", "religion", "faith", "temple"],
    "cjk ideograph-534d": [
        "swastika", "manji", "buddhist swastika", "buddhist symbol", "hindu swastika",
        "hindu symbol", "jain swastika", "jain symbol", "religious symbol", "auspicious symbol",
    ],
    "cjk ideograph-5350": [
        "swastika", "manji", "buddhist swastika", "buddhist symbol", "hindu swastika",
        "hindu symbol", "jain swastika", "jain symbol", "religious symbol", "auspicious symbol",
    ],
    "skull and crossbones": ["poison", "toxic", "pirate", "death symbol", "danger symbol"],
    "caution sign": ["caution", "warning", "warning sign", "hazard"],
    "radioactive sign": ["radiation", "radioactivity", "radiation symbol", "radiation warning"],
    "biohazard sign": ["biohazard", "biological hazard", "biohazard symbol"],
    "hammer and sickle": [
        "communism", "communist", "socialism", "socialist", "marxism", "marxist",
        "soviet", "ussr", "communist symbol", "sickle and hammer",
    ],
}

# Search vocabulary is expanded from each emoji's own name, base name and
# subgroup. This gives every matching emoji useful everyday synonyms while
# avoiding global tags that would make unrelated results noisy.
WORD_KEYWORDS = {
    "happy": ["happiness", "cheerful", "joyful", "glad"],
    "smile": ["smiling", "smiley", "happy", "cheerful"],
    "smiling": ["smile", "smiley", "happy", "cheerful"],
    "grinning": ["grin", "smile", "happy"],
    "grin": ["grinning", "smile", "happy"],
    "laugh": ["laughing", "lol", "haha", "funny"],
    "laughing": ["laugh", "lol", "haha", "funny"],
    "joy": ["joyful", "happy", "delighted"],
    "sad": ["unhappy", "upset", "sorrow", "tears"],
    "crying": ["cry", "weeping", "tears", "sad"],
    "cry": ["crying", "weeping", "tears"],
    "angry": ["anger", "mad", "furious", "rage", "annoyed"],
    "enraged": ["angry", "furious", "mad", "rage"],
    "furious": ["angry", "enraged", "mad", "rage"],
    "surprised": ["astonished", "shocked", "amazed", "wow"],
    "astonished": ["surprised", "shocked", "amazed", "wow"],
    "shocked": ["surprised", "astonished", "amazed"],
    "fear": ["scared", "afraid", "frightened", "horror"],
    "scared": ["afraid", "frightened", "fear", "horror"],
    "worried": ["anxious", "concerned", "nervous"],
    "sleeping": ["sleep", "asleep", "tired", "zzz"],
    "sleepy": ["sleep", "tired", "drowsy", "asleep"],
    "tired": ["sleepy", "exhausted", "sleep"],
    "sick": ["ill", "unwell", "nauseous", "medicine"],
    "love": ["heart", "romance", "affection", "adore"],
    "heart": ["love", "romance", "affection"],
    "kiss": ["kissing", "smooch", "love"],
    "hand": ["hands", "gesture", "palm"],
    "hands": ["hand", "gesture", "palms"],
    "thumbs": ["thumb", "gesture"],
    "thumb": ["thumbs", "gesture"],
    "pointing": ["point", "gesture", "hand"],
    "person": ["people", "human", "someone"],
    "people": ["person", "human", "crowd"],
    "woman": ["female", "lady", "girl", "person"],
    "man": ["male", "guy", "person"],
    "child": ["kid", "young", "boy", "girl"],
    "baby": ["infant", "newborn", "child"],
    "cat": ["kitty", "feline", "kitten"],
    "kitten": ["cat", "kitty", "feline"],
    "dog": ["puppy", "canine", "pet"],
    "puppy": ["dog", "canine", "pet"],
    "rabbit": ["bunny", "hare", "bunny rabbit"],
    "mouse": ["rodent", "mice"],
    "horse": ["pony", "equine"],
    "bird": ["avian", "flying animal"],
    "fish": ["aquatic", "sea life", "seafood"],
    "whale": ["ocean", "sea life", "marine animal"],
    "flower": ["blossom", "bloom", "plant"],
    "tree": ["plant", "forest", "wood"],
    "leaf": ["leaves", "plant", "greenery"],
    "fruit": ["produce", "food", "eat"],
    "vegetable": ["veggie", "produce", "food", "eat"],
    "food": ["meal", "eat", "cuisine"],
    "drink": ["beverage", "drinking", "thirsty"],
    "coffee": ["caffeine", "espresso", "hot drink"],
    "tea": ["hot drink", "beverage"],
    "cookie": ["biscuit", "treat", "dessert"],
    "biscuit": ["cookie", "treat", "dessert"],
    "fries": ["chips", "french fries", "potato"],
    "chips": ["fries", "crisps", "snack"],
    "aubergine": ["eggplant", "vegetable"],
    "eggplant": ["aubergine", "vegetable"],
    "courgette": ["zucchini", "vegetable"],
    "zucchini": ["courgette", "vegetable"],
    "grey": ["gray", "silver"],
    "gray": ["grey", "silver"],
    "purple": ["violet"],
    "violet": ["purple"],
    "colour": ["color", "shade"],
    "color": ["colour", "shade"],
    "car": ["automobile", "auto", "vehicle"],
    "automobile": ["car", "auto", "vehicle"],
    "airplane": ["plane", "aircraft", "flight"],
    "plane": ["airplane", "aircraft", "flight"],
    "bicycle": ["bike", "cycle", "cycling"],
    "bike": ["bicycle", "cycle", "cycling"],
    "motorcycle": ["motorbike", "bike", "motorcycle"],
    "train": ["railway", "railroad", "transit"],
    "bus": ["transit", "public transport"],
    "boat": ["ship", "vessel", "sailing"],
    "ship": ["boat", "vessel", "sailing"],
    "phone": ["telephone", "mobile", "cell phone", "call"],
    "telephone": ["phone", "mobile", "cell phone", "call"],
    "computer": ["pc", "technology", "tech", "device", "electronics"],
    "camera": ["photo", "photography", "picture", "lens"],
    "photo": ["picture", "photography", "camera"],
    "music": ["song", "audio", "sound", "melody"],
    "book": ["reading", "read", "booklet"],
    "money": ["cash", "currency", "payment", "rich"],
    "cash": ["money", "currency", "payment"],
    "clock": ["time", "watch", "hour"],
    "time": ["clock", "hour", "date"],
    "warning": ["caution", "danger", "alert"],
    "arrow": ["direction", "pointing", "navigation"],
    "flag": ["country", "nation", "banner"],
    "country": ["nation", "national", "flag"],
    "sun": ["sunshine", "sunny", "daylight", "weather"],
    "moon": ["lunar", "night", "space", "celestial"],
    "star": ["stars", "starlight", "space", "celestial"],
    "rain": ["rainy", "weather", "shower"],
    "snow": ["snowy", "winter", "weather"],
    "fire": ["flame", "burning", "hot", "lit"],
    "water": ["liquid", "ocean", "sea"],
    "ocean": ["sea", "water", "marine"],
    "sea": ["ocean", "water", "marine"],
    "sport": ["sports", "athletics", "game", "play"],
    "soccer": ["football", "football game"],
    "football": ["football game"],
    "basketball": ["hoop", "sport", "ball"],
    "tennis": ["racket", "racquet", "sport"],
    "party": ["celebration", "celebrate", "event"],
    "gift": ["present", "birthday", "wrapped"],
    "present": ["gift", "birthday", "wrapped"],
    "heartbreak": ["broken heart", "sad", "love"],
    "poo": ["poop", "poo poo", "dung"],
    "poop": ["poo", "dung"],
    "rainbow": ["colorful", "colourful", "pride"],
}

# A compact selection of familiar keyboard faces and kaomoji. Values are kept
# as complete Unicode strings so picking one inserts/copies the exact face.
TEXT_EMOTICON_DEFINITIONS = (
    (
        "( ͡° ͜ʖ ͡°)", "Lenny face",
        ["lenny", "lenny face", "le lenny face", "smug", "smirk"],
        ["kaomoji", "text face", "meme"], 10_000,
    ),
    (
        "¯\\_(ツ)_/¯", "Shrug emoticon",
        ["shrug", "shruggie", "idk", "i don't know", "whatever", "dunno"],
        ["kaomoji", "text face", "uncertainty"], 9_950,
    ),
    (
        "(╯°□°)╯︵ ┻━┻", "Table flip",
        ["table flip", "flip table", "flipping table", "rage quit", "rage", "angry"],
        ["kaomoji", "text face", "anger", "frustration"], 9_900,
    ),
    (
        "(ノಠ益ಠ)ノ彡┻━┻", "Angry table flip",
        ["angry table flip", "table flip", "flip table", "rage", "furious", "rage quit"],
        ["kaomoji", "text face", "anger"], 9_850,
    ),
    (
        "┬─┬ノ( º _ ºノ)", "Put the table back",
        ["table restore", "unflip table", "put table back", "calm down", "fix table"],
        ["kaomoji", "text face", "calm"], 9_800,
    ),
    (
        "ಠ_ಠ", "Disapproval face",
        ["disapproval", "look of disapproval", "judging", "side eye", "skeptical", "annoyed"],
        ["kaomoji", "text face", "judgment"], 9_750,
    ),
    (
        "(⌐■_■)", "Deal with it",
        ["deal with it", "cool", "sunglasses", "awesome", "thug life"],
        ["kaomoji", "text face", "meme"], 9_700,
    ),
    (
        "ლ(ಠ益ಠლ)", "Rage face",
        ["rage", "angry", "furious", "frustrated", "come at me"],
        ["kaomoji", "text face", "anger"], 9_650,
    ),
    (
        "(づ｡◕‿‿◕｡)づ", "Hugging face",
        ["hug", "hugs", "cuddle", "embrace", "love"],
        ["kaomoji", "text face", "affection"], 9_600,
    ),
    (
        "ʕ•ᴥ•ʔ", "Bear face", ["bear", "teddy bear", "cute", "animal"],
        ["kaomoji", "text face", "cute face"], 9_550,
    ),
    (
        "ಥ_ಥ", "Crying face", ["crying", "cry", "tears", "sob", "sad", "devastated"],
        ["kaomoji", "text face", "sad face"], 9_500,
    ),
    (
        "T_T", "Crying emoticon", ["crying", "cry", "tears", "sad", "sob"],
        ["text emoticon", "ascii face", "sad face"], 9_450,
    ),
    (
        ";_;", "Crying emoticon", ["crying", "cry", "tears", "sad", "sob"],
        ["text emoticon", "ascii face", "sad face"], 9_400,
    ),
    (
        ":)", "Smiling emoticon", ["smile", "smiling", "happy", "grin", "cheerful"],
        ["text emoticon", "ascii face", "happy face"], 9_350,
    ),
    (
        ":-)", "Smiling emoticon with nose", ["smile", "smiling", "happy", "grin", "cheerful"],
        ["text emoticon", "ascii face", "happy face"], 9_300,
    ),
    (
        ":D", "Grinning emoticon", ["grin", "grinning", "big smile", "happy", "laugh"],
        ["text emoticon", "ascii face", "happy face"], 9_250,
    ),
    (
        ";)", "Winking emoticon", ["wink", "winking", "playful", "flirty", "joke"],
        ["text emoticon", "ascii face"], 9_200,
    ),
    (
        ":P", "Tongue-out emoticon", ["tongue", "silly", "playful", "teasing", "cheeky"],
        ["text emoticon", "ascii face"], 9_150,
    ),
    (
        ":(", "Frowning emoticon", ["sad", "unhappy", "frown", "upset"],
        ["text emoticon", "ascii face", "sad face"], 9_100,
    ),
    (
        ":'(", "Crying emoticon", ["crying", "cry", "tears", "sad", "sob"],
        ["text emoticon", "ascii face", "sad face"], 9_050,
    ),
    (
        "^_^", "Happy face", ["happy", "smile", "smiling", "cute", "joy"],
        ["kaomoji", "text face", "happy face"], 9_000,
    ),
    (
        "-_-", "Unamused face", ["unamused", "annoyed", "bored", "tired", "meh"],
        ["kaomoji", "text face", "neutral face"], 8_950,
    ),
    (
        "o_O", "Confused face", ["confused", "surprised", "skeptical", "what", "huh"],
        ["kaomoji", "text face", "reaction"], 8_900,
    ),
    (
        ":3", "Cute cat face", ["cat", "kitty", "cute", "smile", "playful"],
        ["text emoticon", "ascii face", "cat face"], 8_850,
    ),
    (
        "(☞ﾟヮﾟ)☞", "Pointing excitedly", ["pointing", "look", "there", "excited", "happy"],
        ["kaomoji", "text face", "gesture"], 8_800,
    ),
    (
        "ヽ(・∀・)ﾉ", "Cheering face", ["cheer", "yay", "happy", "excited", "celebrate"],
        ["kaomoji", "text face", "celebration"], 8_750,
    ),
    (
        "ヾ(＾-＾)ノ", "Waving face", ["wave", "hello", "hi", "greeting", "bye"],
        ["kaomoji", "text face", "greeting"], 8_700,
    ),
    (
        "ヽ(°〇°)ﾉ", "Amazed face", ["wow", "amazed", "surprised", "shocked", "astonished"],
        ["kaomoji", "text face", "reaction"], 8_650,
    ),
    (
        "(╥﹏╥)", "Sobbing face", ["cry", "crying", "sob", "sobbing", "tears", "sad"],
        ["kaomoji", "text face", "sad face"], 8_600,
    ),
)

TEXT_EMOTICONS = [
    {
        "v": value,
        "n": name,
        "c": " ".join(f"{ord(character):04X}" for character in value),
        "g": "Text Emoticons",
        "s": "text-faces",
        "aliases": aliases,
        "keywords": keywords,
        "popularity": popularity,
    }
    for value, name, aliases, keywords, popularity in TEXT_EMOTICON_DEFINITIONS
]


def terms(value):
    """Return searchable lower-case words from an emoji metadata string."""
    return re.findall(r"[a-z0-9]+", unicodedata.normalize("NFKD", value).lower())


def slug(value):
    """Return the familiar underscore form used by emoji shortcodes."""
    return "_".join(terms(value))


def presentation_value(value):
    """Return the presentation-neutral value for a character sequence."""
    # Variation selectors are meaningful only when attached to another scalar.
    # Keep the standalone selector entries distinct in the Unicode catalogue.
    if len(value) <= 1:
        return value
    return value.replace("\ufe0e", "").replace("\ufe0f", "")


STYLE_NAME_PREFIXES = (
    "mathematical ", "script ", "black-letter ", "double-struck ",
    "sans-serif ", "monospace ", "fraktur ",
)
STYLE_NAME_WORDS = ("mathematical",)


def styled_character_base(value, name, character_values):
    """Return the plain character represented by a named Unicode style."""
    base = unicodedata.normalize("NFKC", value)
    normalized_name = name.lower()
    is_named_style = normalized_name.startswith(STYLE_NAME_PREFIXES) or bool(
        set(normalized_name.split()).intersection(STYLE_NAME_WORDS)
    )
    if (
        value == base or len(base) != 1 or base not in character_values
        or not is_named_style
        or base.isspace()
    ):
        return None
    return base


def unique_words(values):
    result = []
    seen = set()
    for value in values:
        value = value.strip().lower()
        if value and value not in seen:
            seen.add(value)
            result.append(value)
    return result


def emoji_subgroup_terms(item):
    """Add subgroup synonyms without mixing unrelated parts of combined groups."""
    subgroup = item.get("s") or ""
    base_name = (item.get("b") or item["n"]).lower()

    if subgroup == "sky & weather":
        values = ["sky"]
        if any(part in base_name for part in ("moon", "sun", "star", "planet", "milky way", "comet")):
            values.extend(["celestial", "space"])
        if any(part in base_name for part in (
            "cloud", "rain", "snow", "tornado", "fog", "wind", "cyclone", "rainbow",
            "umbrella", "thermometer", "sun",
        )):
            values.append("weather")
        if base_name == "high voltage":
            values.extend(["electricity", "lightning"])
        elif base_name == "fire":
            values.extend(["flame", "heat"])
        elif base_name == "droplet":
            values.extend(["water", "drop"])
        elif base_name == "water wave":
            values.extend(["water", "ocean", "wave"])
        return values

    if subgroup == "light & video":
        if base_name in {"movie camera", "film frames", "film projector", "clapper board"}:
            return ["movie", "film", "video", "recording", "media"]
        if base_name == "television":
            return ["tv", "screen", "show", "video", "media"]
        if base_name in {"camera", "camera with flash", "video camera"}:
            return ["camera", "photo", "photography", "lens", "recording"]
        if base_name in {"magnifying glass tilted left", "magnifying glass tilted right"}:
            return ["magnifier", "magnify", "magnification", "zoom", "lens", "search"]
        return ["light", "lighting", "lamp", "glow"]

    return terms(subgroup)


def country_flag_code(value):
    """Return the two-letter regional-indicator code used by country flags."""
    scalars = [ord(character) for character in value]
    if len(scalars) != 2 or any(not 0x1F1E6 <= scalar <= 0x1F1FF for scalar in scalars):
        return None
    return "".join(chr(scalar - 0x1F1E6 + ord("a")) for scalar in scalars)


def emoji_keywords(item, extra_aliases=()):
    """Merge explicit metadata with useful names and taxonomy terms."""
    values = list(item.get("keywords") or [])
    aliases = list(item.get("aliases") or [])
    values.extend(aliases)
    for alias in aliases:
        values.append(slug(alias))
        values.extend(terms(alias))
    name = item["n"]
    values.append(slug(name))
    values.extend(terms(name))
    values.extend(COMMON_ALIASES.get(name.lower(), []))
    values.extend(SYMBOL_ALIASES.get(name.lower(), []))
    if item.get("g") == "Flags" and item.get("s") == "country-flag":
        code = country_flag_code(item["v"])
        if code:
            values.append(code)
            values.append(f"countrycode_{code}")
            if code == "gb":
                values.append("uk")
                values.append("countrycode_uk")
    if "hyphen" in name.lower():
        values.append("dash")
    if len(item["v"]) == 1 and unicodedata.category(item["v"]).startswith("P"):
        values.append("punctuation")
    if item.get("b") and item["b"].lower() != name.lower():
        values.append(slug(item["b"]))
        values.extend(terms(item["b"]))
        values.extend(COMMON_ALIASES.get(item["b"].lower(), []))
        values.extend(SYMBOL_ALIASES.get(item["b"].lower(), []))
    base_name = (item.get("b") or name).lower()
    values.extend(EMOJI_SEARCH_ALIASES.get(base_name, []))
    if item.get("s") == "person-gesture":
        subject, _, gesture = base_name.partition(" ")
        if subject in {"man", "woman"}:
            values.extend(EMOJI_SEARCH_ALIASES.get(f"person {gesture}", []))
    # Curated synonyms accept both natural-language and shortcode spelling,
    # just like explicit aliases. Variants inherit the same base vocabulary.
    for alias in list(values):
        values.append(slug(alias))
        values.extend(terms(alias))
    taxonomy_terms = [
        *GROUP_KEYWORDS.get(item.get("g"), []),
        *SUBGROUP_KEYWORDS.get(item.get("s"), []),
    ]
    values.extend(taxonomy_terms)
    for keyword in taxonomy_terms:
        values.append(slug(keyword))
        values.extend(terms(keyword))
    # Category names are useful for presentation, but indexing them makes a
    # query such as "smile" match every item in the "Smileys & Emotion"
    # category. Subgroup words are more specific; combined subgroups are
    # handled above so a moon does not match a weather search, for example.
    values.extend(emoji_subgroup_terms(item))
    semantic_sources = [name, item.get("b") or "", item.get("s") or ""]
    for source in semantic_sources:
        for word in terms(source):
            values.extend(WORD_KEYWORDS.get(word, []))
    for alias in extra_aliases:
        values.append(alias)
        values.append(slug(alias))
        values.extend(terms(alias))
    return unique_words(values)


def character_fingerprint(characters):
    """Ranges use catalog order, including multi-scalar text faces."""
    data = "\n".join(item["c"] + ":" + item["n"] for item in characters)
    return hashlib.sha256(data.encode("utf-8")).hexdigest()


def load_character_aliases(source, characters, offset):
    """Translate contiguous character indices into absolute SQLite positions."""
    path = source.with_name("CharacterSearchAliases.json")
    if not path.exists() and source.name != "UnicodeCatalog.json":
        return [], [], {}
    data = json.loads(path.read_text(encoding="utf-8"))
    if (not isinstance(data, dict) or data.get("schema_version") != 1
            or data.get("fingerprint") != character_fingerprint(characters)):
        raise ValueError("Stale character vocabulary; regenerate CharacterSearchAliases.json")
    ranges = []
    expected = 0
    for start, end, english, polish in data["ranges"]:
        if (type(start) is not int or type(end) is not int or start != expected or end < start
                or not all(isinstance(text, str) and text.strip() for text in (english, polish))):
            raise ValueError(f"Invalid character search range at {expected}")
        ranges.append((offset + start, offset + end, english, polish))
        expected = end + 1
    if expected != len(characters):
        raise ValueError("Character search ranges do not cover the entire catalog")
    positions = {item["c"]: pos for pos, item in enumerate(characters, offset)}
    labels = []
    for code, (english, polish) in data["labels"].items():
        if code not in positions:
            raise ValueError(f"Unknown character label: {code}")
        for language, words in (("en", english), ("pl", polish)):
            if not isinstance(words, list) or not all(isinstance(w, str) and w.strip() for w in words):
                raise ValueError(f"Invalid {language} labels: {code}")
            labels.extend((language, word, positions[code]) for word in words)
    definitions = data["definitions"]
    if not all(code in positions and isinstance(text, str) and text.strip() for code, text in definitions.items()):
        raise ValueError("Invalid Unihan definitions")
    return ranges, labels, definitions


def character_aliases(item):
    """Return useful shorthand aliases derived from a Unicode character name."""
    name = item["n"].lower()
    aliases = []
    match = re.search(r"\b(capital|small) letter (.+)$", name)
    if match:
        case, remainder = match.groups()
        shorthand = slug(remainder)
        if shorthand:
            aliases.append(f"{'uppercase' if case == 'capital' else 'lowercase'}_{shorthand}")
            aliases.append(f"{case}_{shorthand}")
    return aliases


def codepoint_aliases(item):
    """Return searchable Unicode codepoint spellings for a catalog entry."""
    codepoints = [value.lower() for value in item["c"].split() if value]
    aliases = [f"u+{value}" for value in codepoints]
    aliases.extend(f"0x{value}" for value in codepoints)
    return aliases


def character_keywords(item, transliterations=None):
    """Merge explicit metadata with searchable aliases for every Unicode character."""
    values = list(item.get("keywords") or [])
    aliases = list(item.get("aliases") or [])
    values.extend(aliases)
    for alias in aliases:
        values.append(slug(alias))
        values.extend(terms(alias))
    name = item["n"]
    values.append(slug(name))
    values.extend(terms(name))
    values.extend(SYMBOL_ALIASES.get(name.lower(), []))
    if "hyphen" in name.lower():
        values.append("dash")
    if len(item["v"]) == 1 and unicodedata.category(item["v"]).startswith("P"):
        values.append("punctuation")
    if item.get("g") == "Text Emoticons":
        values.extend(["text emoji", "text emoticon", "text face", "kaomoji", "ascii face", "reaction"])
        return unique_words(values)
    if "runic" in name.split():
        values.extend(["run", "rune", "runes", "runic"])
    values.extend(character_aliases(item))
    values.extend(codepoint_aliases(item))
    # Keep readings in their own namespace so single-letter transliterations
    # do not accidentally match every word beginning with the same letter.
    values.extend(
        "romanization:" + reading
        for reading in (transliterations or {}).get(item["c"], [])
    )
    return unique_words(values)


def load_transliterations(source):
    """Load the checked-in offline ICU readings beside the source catalog.

    Tiny/custom catalogs need not ship the resource. If it exists, malformed
    data is an error rather than silently dropping search coverage.
    """
    path = source.with_name("UnicodeTransliterations.json")
    if not path.exists():
        return {}
    readings = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(readings, dict):
        raise ValueError("Invalid transliteration resource")
    normalized = {}
    for codepoints, aliases in readings.items():
        if (not isinstance(codepoints, str)
                or re.fullmatch(r"[0-9A-F]{4,6}", codepoints) is None
                or not isinstance(aliases, list)
                or not aliases
                or not all(isinstance(alias, str) and alias.strip() for alias in aliases)):
            raise ValueError(f"Invalid transliterations for {codepoints!r}")
        normalized[codepoints] = unique_words(
            unicodedata.normalize("NFC", alias.lower()) for alias in aliases
        )
    return normalized


def polish_label(value):
    value = unicodedata.normalize("NFKD", value).lower().replace("ł", "l")
    return "".join(char for char in value if not unicodedata.combining(char))


def polish_search_terms(values):
    """Normalize Polish labels for locale-specific prefix search."""
    normalized = []
    for value in values:
        normalized.extend(re.findall(r"[a-z0-9]+", polish_label(value)))
    return unique_words(normalized)


def load_symbol_associations(source):
    """Load the checked-in Polish symbol/association curation by exact codepoints."""
    path = source.with_name("UnicodeSymbolAssociations.json")
    if not path.exists():
        return {}
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or data.get("schema_version") != 1 or data.get("language") != "pl":
        raise ValueError("Invalid Polish Unicode symbol association resource header")
    symbols = data.get("symbols")
    if not isinstance(symbols, list) or not symbols:
        raise ValueError("Polish Unicode symbol associations must contain symbols")
    result = {}
    for index, symbol in enumerate(symbols):
        if not isinstance(symbol, dict):
            raise ValueError(f"Invalid Polish symbol association at position {index}")
        codepoints = symbol.get("codepoints")
        associations = symbol.get("associations")
        if (
            not isinstance(codepoints, list) or not codepoints
            or not all(isinstance(codepoint, str) and re.fullmatch(r"U\+[0-9A-Fa-f]{4,6}", codepoint)
                       for codepoint in codepoints)
            or not isinstance(symbol.get("symbol"), str)
            or not isinstance(symbol.get("name_pl"), str)
            or not isinstance(symbol.get("category"), str)
            or not isinstance(associations, list)
            or not associations or not all(isinstance(value, str) and value.strip() for value in associations)
        ):
            raise ValueError(f"Invalid Polish symbol association fields at position {index}")
        codepoint_key = " ".join(codepoint[2:].upper() for codepoint in codepoints)
        if codepoint_key in result:
            raise ValueError(f"Duplicate Polish symbol association codepoints: {codepoint_key}")
        values = [symbol["name_pl"], symbol["category"].replace("_", " "), *associations]
        result[codepoint_key] = (symbol["symbol"], polish_search_terms(values))
    return result


def emoji_popularity(item):
    """Return a stable, positive search priority for every emoji."""
    name = item["n"].lower()
    if name in POPULAR_EMOJI:
        return POPULAR_EMOJI[name]
    # Base-name scores keep every skin-tone/gender variant in one rank band.
    base_name = (item.get("b") or "").lower()
    if base_name in POPULAR_EMOJI:
        return POPULAR_EMOJI[base_name]
    group_score = GROUP_POPULARITY.get(item.get("g"), 200)
    subgroup_score = min(90, len(terms(item.get("s") or "")) * 15)
    alias_score = min(60, len(COMMON_ALIASES.get(name, [])) * 15)
    return group_score + subgroup_score + alias_score


APPLE_EMOJI_FAMILIES = (
    ("👨‍🤝‍👨", "👬", True),
    ("👩‍🤝‍👩", "👭", True),
    ("👩‍🤝‍👨", "👫", True),
    ("🫱‍🫲", "🤝", True),
    ("🧑‍❤️‍💋‍🧑", "💏", False),
    ("🧑‍❤️‍🧑", "💑", False),
    ("🧑‍🐰‍🧑", "👯", False),
    ("👩‍🐰‍👩", "👯‍♀️", False),
    ("👨‍🐰‍👨", "👯‍♂️", False),
    ("🧑‍🫯‍🧑", "🤼", False),
    ("👩‍🫯‍👩", "🤼‍♀️", False),
    ("👨‍🫯‍👨", "🤼‍♂️", False),
    ("👪", "👪", False),
)
COMPACT_EMOJI = {
    joined.replace("\ufe0f", ""): compact.replace("\ufe0f", "")
    for joined, compact, _ in APPLE_EMOJI_FAMILIES
}
POLISH_TONES = {
    "🏻": "jasna karnacja jasny odcień skóry",
    "🏼": "średnio jasna karnacja średniojasny odcień skóry",
    "🏽": "średnia karnacja średni odcień skóry",
    "🏾": "średnio ciemna karnacja średniociemny odcień skóry",
    "🏿": "ciemna karnacja ciemny odcień skóry",
}


def emoji_alias_key(value):
    """Use one vocabulary for all tones, including mixed and Apple ZWJ pairs."""
    neutral = re.sub("[🏻-🏿\ufe0f]", "", value)
    return COMPACT_EMOJI.get(neutral, neutral)


def load_emoji_aliases(source, emoji):
    path = source.with_name("EmojiSearchAliases.json")
    if not path.exists() and source.name != "UnicodeCatalog.json":
        return {}  # Small standalone fixture catalogs need no bundled resources.
    data = json.loads(path.read_text(encoding="utf-8"))
    entries = data.get("emoji")
    if data.get("schema_version") != 1 or not isinstance(entries, dict):
        raise ValueError("Invalid emoji search aliases")
    missing_or_stale = {emoji_alias_key(item["v"]) for item in emoji} ^ entries.keys()
    if missing_or_stale:
        raise ValueError(f"Emoji alias coverage mismatch: {sorted(missing_or_stale)}")
    for key, entry in entries.items():
        for language in ("en", "pl"):
            words = entry.get(language) if isinstance(entry, dict) else None
            if (not isinstance(words, list) or not words
                    or not all(isinstance(word, str) for word in words) or words != unique_words(words)):
                raise ValueError(f"Invalid {language} aliases for {key}")
    return entries


def apple_emoji_variants(emoji):
    """Complete Apple's alternate encodings without replacing Unicode's RGI forms.

    Uniform-tone pairs sometimes use two people/hands joined with ZWJ on Apple
    platforms, while Unicode lists the compact forms as fully qualified. These
    additions share the original metadata and variant groups. No system files
    or private APIs are needed to build the portable catalog.
    """
    tones = (
        ("", ""),
        ("🏻", "light skin tone"),
        ("🏼", "medium-light skin tone"),
        ("🏽", "medium skin tone"),
        ("🏾", "medium-dark skin tone"),
        ("🏿", "dark skin tone"),
    )
    by_value = {item["v"]: item for item in emoji}
    existing = set(by_value)
    additions = []
    for joined, compact, include_neutral in APPLE_EMOJI_FAMILIES:
        base = by_value.get(compact)
        if base is None:
            continue
        for modifier, tone_name in tones:
            if not modifier and not include_neutral:
                continue
            value = "".join(
                scalar + modifier if scalar in "👨👩🧑👪🫱🫲" else scalar
                for scalar in joined
            )
            if value in existing:
                continue
            compact_value = compact[0] + modifier + compact[1:]
            template = by_value.get(compact_value)
            if template is None and compact != "👪":
                continue
            item = dict(template or base)
            item["v"] = value
            item["c"] = " ".join(f"{ord(scalar):04X}" for scalar in value)
            if template is None:
                item["n"] = f"{base['n']}: {tone_name}"
            additions.append(item)
            existing.add(value)
    return additions


def build(source: Path, destination: Path):
    catalog = json.loads(source.read_text(encoding="utf-8"))
    transliterations = load_transliterations(source)
    symbol_associations = load_symbol_associations(source)
    matched_association_codepoints = set()
    emoji = catalog["emoji"] + apple_emoji_variants(catalog["emoji"])
    emoji_aliases = load_emoji_aliases(source, emoji)
    characters = catalog["characters"] + TEXT_EMOTICONS
    ranges, labels, definitions = load_character_aliases(source, characters, len(emoji))
    variants = Counter(item.get("b") for item in emoji if item.get("b"))
    character_values = {
        unicodedata.normalize("NFC", item["v"]) for item in characters
    }
    presentation_variants = set()
    for item in emoji:
        value = unicodedata.normalize("NFC", item["v"])
        neutral = presentation_value(value)
        if neutral != value and neutral in character_values:
            presentation_variants.add(neutral)
    # Unicode's mathematical alphabets use compatibility mappings to describe
    # the plain letter/digit. Use those mappings for the style picker,
    # including non-Latin mathematical alphabets such as Arabic, while keeping
    # unrelated compatibility characters (for example circled numbers,
    # superscripts and contextual Arabic presentation forms) separate.
    style_variants = {}
    for item in characters:
        value = unicodedata.normalize("NFC", item["v"])
        base = styled_character_base(value, item["n"], character_values)
        if base:
            style_variants.setdefault(base, set()).add(value)
    style_groups = {}
    for base, values in style_variants.items():
        group = f"mathematical:{base}"
        style_groups[base] = group
        for value in values:
            style_groups[value] = group
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, suffix=".sqlite", delete=False) as temporary:
        temporary_path = Path(temporary.name)
    try:
        connection = sqlite3.connect(temporary_path)
        try:
            connection.executescript("""
                PRAGMA user_version = 5;
                CREATE TABLE characters (
                    position INTEGER PRIMARY KEY,
                    value TEXT NOT NULL,
                    presentation_value TEXT NOT NULL,
                    name TEXT NOT NULL,
                    codepoints TEXT NOT NULL,
                    category TEXT,
                    subgroup TEXT,
                    base_name TEXT,
                    keywords TEXT NOT NULL,
                    popularity INTEGER NOT NULL,
                    has_variants INTEGER NOT NULL,
                    searchable TEXT NOT NULL
                );
                CREATE TABLE localized_symbols (
                    position INTEGER PRIMARY KEY,
                    searchable TEXT NOT NULL
                );
                CREATE TABLE localized_emoji (
                    position INTEGER PRIMARY KEY,
                    name TEXT NOT NULL,
                    searchable TEXT NOT NULL
                );
                CREATE TABLE character_aliases (
                    first_position INTEGER PRIMARY KEY,
                    last_position INTEGER NOT NULL,
                    english TEXT NOT NULL,
                    polish TEXT NOT NULL
                );
                CREATE TABLE character_labels (
                    language TEXT NOT NULL,
                    label TEXT NOT NULL,
                    position INTEGER NOT NULL,
                    PRIMARY KEY(language, label, position)
                ) WITHOUT ROWID;
                CREATE TABLE diacritic_characters (
                    position INTEGER PRIMARY KEY
                );
            """)
            rows = []
            localized_symbol_rows = []
            localized_emoji_rows = []
            diacritic_positions = []
            for position, item in enumerate(emoji + characters):
                is_emoji = position < len(emoji)
                raw_keywords = item.get("keywords", [])
                raw_aliases = item.get("aliases", [])
                if raw_keywords is None:
                    raw_keywords = []
                if raw_aliases is None:
                    raw_aliases = []
                if not isinstance(raw_keywords, list) or not all(isinstance(word, str) for word in raw_keywords):
                    raise ValueError(f"Invalid keywords at position {position}")
                if not isinstance(raw_aliases, list) or not all(isinstance(word, str) for word in raw_aliases):
                    raise ValueError(f"Invalid aliases at position {position}")
                if is_emoji:
                    aliases = emoji_aliases.get(emoji_alias_key(item["v"]), {})
                    keywords = emoji_keywords(item, aliases.get("en", ()))
                    if aliases:
                        tones = [label for tone, label in POLISH_TONES.items() if tone in item["v"]]
                        words = polish_search_terms(aliases["pl"] + tones)
                        name = polish_label(aliases["pl"][0])
                        localized_emoji_rows.append((position, name, " ".join(words)))
                    popularity = item.get("popularity", emoji_popularity(item))
                else:
                    keywords = character_keywords(item, transliterations)
                    popularity = item.get("popularity", 0)
                if keywords is None:
                    keywords = []
                if popularity is None:
                    popularity = 0
                if not isinstance(keywords, list) or not all(isinstance(word, str) for word in keywords):
                    raise ValueError(f"Invalid keywords at position {position}")
                if type(popularity) is not int:
                    raise ValueError(f"Invalid popularity at position {position}")
                searchable_values = [item["n"], item["c"]]
                searchable_values.extend(keywords)
                if not is_emoji and item["c"] in definitions:
                    searchable_values.append(definitions[item["c"]])
                searchable = " ".join(searchable_values).lower()
                codepoint_key = " ".join(item["c"].upper().split())
                association = symbol_associations.get(codepoint_key)
                if association:
                    if unicodedata.normalize("NFC", item["v"]) != unicodedata.normalize("NFC", association[0]):
                        raise ValueError(f"Symbol value does not match mapped codepoints {codepoint_key}")
                    matched_association_codepoints.add(codepoint_key)
                    localized_symbol_rows.append((position, " ".join(association[1])))
                value = unicodedata.normalize("NFC", item["v"])
                decomposition = unicodedata.normalize("NFD", value)
                upper_name = item["n"].upper()
                if (
                    any(unicodedata.category(character).startswith("M") for character in decomposition)
                    or (" LETTER " in upper_name and " WITH " in upper_name)
                    or "ACCENT" in upper_name
                    or "DIACRITIC" in upper_name
                ):
                    diacritic_positions.append((position,))
                style_group = None if is_emoji else style_groups.get(value)
                base_name = item.get("b") if is_emoji else style_group
                has_variants = (
                    (is_emoji and variants[item.get("b")] > 1)
                    or presentation_value(value) in presentation_variants
                    or style_group is not None
                )
                rows.append((
                    position, value, presentation_value(value), item["n"], item["c"],
                    item.get("g"), item.get("s"), base_name,
                    json.dumps(keywords, ensure_ascii=False), popularity,
                    int(has_variants),
                    searchable,
                ))
            missing_associations = set(symbol_associations) - matched_association_codepoints
            if missing_associations:
                raise ValueError(
                    "Polish symbol associations have no matching catalog entries: "
                    + ", ".join(sorted(missing_associations))
                )
            connection.executemany("INSERT INTO characters VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", rows)
            connection.executemany("INSERT INTO localized_symbols VALUES (?,?)", localized_symbol_rows)
            connection.executemany("INSERT INTO localized_emoji VALUES (?,?,?)", localized_emoji_rows)
            connection.executemany("INSERT INTO character_aliases VALUES (?,?,?,?)", ranges)
            connection.executemany("INSERT INTO character_labels VALUES (?,?,?)", labels)
            connection.executemany("INSERT INTO diacritic_characters VALUES (?)", diacritic_positions)
            connection.executescript("""
                CREATE INDEX characters_value ON characters(value, position);
                CREATE INDEX characters_presentation ON characters(presentation_value, position);
                CREATE INDEX characters_variants ON characters(base_name, position);
                CREATE INDEX characters_rank ON characters(popularity DESC, position);
                CREATE INDEX characters_emoji ON characters(position) WHERE category IS NOT NULL;
                -- Materialize the unfiltered order from UnicodeDatabase.groupedQuery.
                -- Installed font coverage and active skin tone stay runtime decisions.
                CREATE TABLE picker_order (
                    ordinal INTEGER PRIMARY KEY,
                    position INTEGER NOT NULL,
                    value TEXT NOT NULL
                );
                INSERT INTO picker_order(position, value)
                WITH variants AS (
                    SELECT position, presentation_value,
                           CASE WHEN has_variants = 1 THEN 'b:' || base_name
                                ELSE 'v:' || presentation_value END AS group_key
                    FROM characters WHERE base_name IS NOT NULL
                ), representatives AS (
                    SELECT group_key, CASE WHEN substr(group_key, 1, 2) = 'b:'
                                      THEN MAX(position) ELSE MIN(position) END AS position
                    FROM variants GROUP BY group_key
                ), groups_in_order AS (
                    SELECT COALESCE(v.group_key, 'v:' || c.presentation_value) AS group_key,
                           MIN(c.position) AS first_position
                    FROM characters c LEFT JOIN variants v ON v.presentation_value = c.presentation_value
                    GROUP BY COALESCE(v.group_key, 'v:' || c.presentation_value)
                )
                SELECT c.position, c.value FROM groups_in_order g
                LEFT JOIN representatives r ON r.group_key = g.group_key
                JOIN characters c ON c.position = COALESCE(r.position, g.first_position)
                ORDER BY g.first_position, g.group_key;
                ANALYZE;
            """)
            connection.commit()
            if connection.execute("PRAGMA quick_check").fetchone()[0] != "ok":
                raise ValueError("Invalid generated database")
        finally:
            connection.close()
        temporary_path.chmod(0o644)
        temporary_path.replace(destination)
    finally:
        temporary_path.unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    arguments = parser.parse_args()
    build(arguments.source, arguments.destination)
