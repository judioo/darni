#!/usr/bin/env python3
"""The owner-data watch's journal save rule, as cases both of its looks must pass.

  make-cases.py            write the case folders beside this file again
  make-cases.py --list     print each case's name and what it expects

The rule has two implementations that must never differ: `OwnerJournalSave` (Swift, the
self-test's look) and `journal_look` / `journal_verdict` in `scripts/release/owner-data-watch.py`
(the look that decides). Each folder here is one case:

  before.json   sidebar.json at the first look
  after.json    sidebar.json at the last look
  case.json     {"what": the case in a line,
                 "began", "ended": the run, in seconds since 1970,
                 "verdict": "journal-save" or "other",
                 "fields": for a journal save, the fields that moved with their numbers, exactly,
                 "reason": for anything else, words the reason must have}

`OwnerJournalSaveTests` (swift test) and `test_owner_data_watch.py` both read every folder. A new
case is one more entry in `cases()` below and one run of this script; `test_owner_data_watch.py`
fails while the folders are not what this script writes.

The files are made up: a sidebar in the shape Darni saves (pretty printed, sorted keys, its
dictionaries keyed by an id as flat lists), with four tabs and no real page.
"""
import json
import os
from pathlib import Path
import shutil
import sys

HERE = Path(__file__).resolve().parent

TAB1, TAB2, TAB3, TAB4 = (f"0000000{n}-AAAA-4AAA-8AAA-00000000000{n}" for n in range(1, 5))
SPACE, FOLDER1, FOLDER2, SPLIT, PROFILE, DEVICE = (f"1000000{n}-BBBB-4BBB-8BBB-00000000000{n}" for n in range(1, 7))
SECRET_TITLE = "Quarterly numbers, do not share"
SECRET_ADDRESS = "https://private.example/inbox?id=7781"
# Swift's Date is saved as seconds since 2001-01-01.
EPOCH = 978307200.0
# A save stamped 300 s after the one before it, in a run that began 100 s before it and ended 200 s after.
STAMP_BEFORE, STAMP_AFTER = 786890000.5, 786890300.25
BEGAN, ENDED = STAMP_AFTER + EPOCH - 100, STAMP_AFTER + EPOCH + 200
# The slack either side of the run, as the rule has it.
SLACK = 5.0

MORE = "more than lastFlushedSequence and journalPersistedTail's sequence and timestamp differs in its data"
NOT_JSON = "it cannot be read as JSON"
KEY_TWICE = "it has a key twice in one object"
MOVED = (f"lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
         f"journalPersistedTail[0].timestamp {STAMP_BEFORE!r} → {STAMP_AFTER!r}")


def flat(dictionary, order=0):
    """A Swift dictionary keyed by an id as JSONEncoder writes it: [key, value, key, value, …],
    in an order that is not fixed (`order` turns the pairs)."""
    pairs = list(dictionary.items())
    pairs = pairs[order % len(pairs):] + pairs[:order % len(pairs)] if pairs else pairs
    return [part for pair in pairs for part in pair]


def value_of(pairs, key):
    """The value under `key` in a dictionary written as a flat list, wherever its pair stands."""
    return pairs[pairs.index(key) + 1]


def sidebar(flushed=41, tail=((42, STAMP_BEFORE),), order=0, edit=None, indent=2, ascii_only=True):
    """A sidebar.json in the shape Darni saves. `edit` changes the data before it is written."""
    tabs = {
        TAB1: {"id": TAB1, "title": SECRET_TITLE, "url": SECRET_ADDRESS, "lastActiveAt": 786889000.125},
        TAB2: {"id": TAB2, "title": "Two", "url": "https://two.example/"},
        TAB3: {"id": TAB3, "title": "Three", "url": "https://three.example/"},
        TAB4: {"id": TAB4, "title": "Four", "url": "https://four.example/"},
    }
    data = {
        "schemaVersion": 10,
        "lastFlushedSequence": flushed,
        "journalPersistedTail": [{"deviceID": DEVICE, "mutation": {"upsertItem": {"id": TAB3}}, "sequence": sequence, "timestamp": stamp}
                                 for sequence, stamp in tail],
        "activeSpaceID": SPACE,
        "selectedItemID": TAB1,
        "spaces": [{"id": SPACE, "name": "Personal", "arcImportedItemIDs": [TAB1, TAB2, TAB3, TAB4]}],
        "expandedFolderIDs": [FOLDER1, FOLDER2],
        "tabsByID": flat(tabs, order),
        "foldersByID": flat({FOLDER1: {"title": "Work", "childIDs": [TAB1, TAB2]}, FOLDER2: {"title": "Home", "childIDs": []}}, order),
        "spaceContainers": flat({SPACE: {"pinned": {"childIDs": [FOLDER1, FOLDER2]}, "unpinned": {"childIDs": [TAB3, TAB4]}}}, order),
        "splitsByID": flat({SPLIT: {"id": SPLIT, "widthFactors": [TAB1, 0.5, TAB2, 0.5]}}, order),
        "lastActiveSpaceByProfile": flat({PROFILE: SPACE}, order),
        "closedTabStack": {"entries": []},
        "commandBarUsageBumps": {"two.example": 3},
    }
    if edit:
        edit(data)
    separators = None if indent is not None else (",", ":")
    return json.dumps(data, indent=indent, sort_keys=True, ensure_ascii=ascii_only, separators=separators).encode("utf-8")


def saved(edit=None, order=1, **more):
    """The base file after one more journal entry: the three numbers moved, the pairs turned."""
    return sidebar(flushed=42, tail=((43, STAMP_AFTER),), order=order, edit=edit, **more)


def swapped(old, new, count=1):
    """The saved file with one piece of its text written another way."""
    def change(data):
        assert data.count(old.encode()) == count, (old, data.count(old.encode()))
        return data.replace(old.encode(), new.encode())
    return change


def cases():
    """Every case: (name, before, after, case)."""
    found = []

    def case(name, what, after, before=None, began=BEGAN, ended=ENDED, fields=None, reason=None):
        assert (fields is None) != (reason is None), name
        assert name not in [entry[0] for entry in found], name
        found.append((name, sidebar() if before is None else before, after,
                      {"what": what, "began": began, "ended": ended, "verdict": "journal-save" if fields else "other",
                       "fields": fields, "reason": reason}))

    def last(why):
        return "at the last look " + why

    def first(why):
        return "at the first look " + why

    # The save itself

    case("save-three-fields", "the three numbers moved and the dictionaries' pairs in another order", saved(), fields=MOVED)
    case("save-same-order", "the three numbers moved and nothing else, not even an order", saved(order=0), fields=MOVED)
    case("save-two-in-one-run", "two saves between the looks", sidebar(flushed=43, tail=((44, STAMP_AFTER),), order=2),
         fields=f"lastFlushedSequence 41 → 43, journalPersistedTail[0].sequence 42 → 44, "
                f"journalPersistedTail[0].timestamp {STAMP_BEFORE!r} → {STAMP_AFTER!r}")
    case("save-flush-alone", "an empty tail at both looks, and the flushed sequence risen", sidebar(flushed=42, tail=(), order=1),
         before=sidebar(flushed=41, tail=()), fields="lastFlushedSequence 41 → 42")
    case("save-other-spacing", "the same save printed with other spacing: spaces between tokens are not data", saved(indent=1), fields=MOVED)
    case("save-compact", "the same save printed with no spacing at all", saved(indent=None), fields=MOVED)
    for name, stamp in (("save-stamp-near-start", STAMP_AFTER - 100 - SLACK + 1), ("save-stamp-near-end", STAMP_AFTER + 200 + SLACK - 1)):
        case(name, "a new entry stamped within the slack outside the run", sidebar(flushed=42, tail=((43, stamp),)),
             fields=f"lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
                    f"journalPersistedTail[0].timestamp {STAMP_BEFORE!r} → {stamp!r}")

    def accents(data): value_of(data["tabsByID"], TAB2)["title"] = "Café \U0001F600   \"quoted\" \\ / \t end"
    case("save-escapes-are-the-same-text", "one text written with \\u escapes at one look and as itself at the other",
         saved(edit=accents, ascii_only=False), before=sidebar(edit=accents, ascii_only=True), fields=MOVED)

    def looks_like_json(data): value_of(data["tabsByID"], TAB2)["title"] = '{"a":1,"a":2} [1,] NaN'
    case("save-text-that-looks-like-json", "a title whose text is JSON with a key twice: text, not structure",
         saved(edit=looks_like_json), before=sidebar(edit=looks_like_json), fields=MOVED)

    def deep(levels):
        # Written with no spacing: pretty printed, each level would add a line of its own depth.
        def edit(data):
            value = 7
            for _ in range(levels):
                value = [value]
            data["deep"] = value
        return edit
    case("save-nested-400-deep", "a value 400 lists deep at both looks", saved(edit=deep(400), indent=None), before=sidebar(edit=deep(400), indent=None), fields=MOVED)
    case("save-nested-at-the-limit", "a value whose innermost list is the 512th thing inside another, at both looks",
         saved(edit=deep(511), indent=None), before=sidebar(edit=deep(511), indent=None), fields=MOVED)

    odd_numbers = swapped('"schemaVersion": 10', '"big": [123456789012345678901234567890, 1E400, -0, 0.10], "schemaVersion": 10')
    case("save-odd-numbers", "numbers no machine word holds, the same text at both looks", odd_numbers(saved()),
         before=odd_numbers(sidebar()), fields=MOVED)

    # One thing more

    def title(data): value_of(data["tabsByID"], TAB1)["title"] = "Another"
    def address(data): value_of(data["tabsByID"], TAB1)["url"] = "https://elsewhere.example/"
    def one_byte_more(data): value_of(data["tabsByID"], TAB2)["title"] += "!"
    def number(data): value_of(data["tabsByID"], TAB1)["lastActiveAt"] += 0.001
    def selection(data): data["selectedItemID"] = TAB2
    def key_added(data): value_of(data["tabsByID"], TAB2)["isUnread"] = True
    def key_removed(data): del value_of(data["tabsByID"], TAB2)["url"]
    def top_key_added(data): data["archivedTabs"] = []
    def tab_added(data): data["tabsByID"] += ["00000009-AAAA-4AAA-8AAA-000000000009", {"title": "New"}]
    def tab_removed(data): del data["tabsByID"][6:]
    def true_for_one(data): data["commandBarUsageBumps"]["two.example"] = True
    def text_for_a_number(data): data["schemaVersion"] = "10"
    def version(data): data["schemaVersion"] = 11
    def null_for_text(data): data["selectedItemID"] = None
    def empty_for_null(data): data["closedTabStack"] = {"entries": [None]}
    for edit, what in ((title, "a tab's title"), (address, "a tab's address"), (one_byte_more, "one byte more in a title"),
                       (number, "a tab's last-active time"), (selection, "the selection"), (key_added, "a key added to a tab"),
                       (key_removed, "a key removed from a tab"), (top_key_added, "a key added to the file"), (tab_added, "a tab added"),
                       (tab_removed, "a tab removed"), (true_for_one, "true where a number was"), (text_for_a_number, "text where a number was"),
                       (version, "the schema version"), (null_for_text, "null where text was"), (empty_for_null, "a null added to a list")):
        case("more-" + edit.__name__.replace("_", "-"), f"the save, and {what} changed", saved(edit=edit), reason=MORE)
    case("more-number-with-a-fraction", "the save, and 10 written as 10.0: a number is compared as it is written",
         swapped('"schemaVersion": 10', '"schemaVersion": 10.0')(saved()), reason=MORE)
    case("more-number-with-an-exponent", "the save, and a time written with an exponent: the same value, other text",
         swapped("786889000.125", "7.86889000125e8")(saved()), reason=MORE)
    case("more-number-with-a-zero-more", "the save, and 0.5 written as 0.50", swapped("0.5", "0.50", count=2)(saved()), reason=MORE)

    def rows(data): value_of(data["spaceContainers"], SPACE)["unpinned"]["childIDs"].reverse()
    def folder_rows(data): value_of(data["foldersByID"], FOLDER1)["childIDs"].reverse()
    def expanded(data): data["expandedFolderIDs"].reverse()
    def imported(data): data["spaces"][0]["arcImportedItemIDs"] = [TAB3, TAB4, TAB1, TAB2]
    def nested_pairs(data): value_of(data["splitsByID"], SPLIT)["widthFactors"] = [TAB2, 0.5, TAB1, 0.5]
    def values_swapped(data):
        tabs = data["tabsByID"]
        first_value, second_value = tabs.index(TAB1) + 1, tabs.index(TAB2) + 1
        tabs[first_value], tabs[second_value] = tabs[second_value], tabs[first_value]
    for edit, what in ((rows, "a space's rows in another order"), (folder_rows, "a folder's rows in another order"),
                       (expanded, "the expanded folders in another order"), (imported, "a space's imported ids in another order"),
                       (nested_pairs, "the pairs of a dictionary inside a value in another order (not one of the named top-level ones)"),
                       (values_swapped, "two tabs' values under each other's keys: other data, not another order")):
        case("order-" + edit.__name__.replace("_", "-"), f"the save, and {what}", saved(edit=edit, order=0), reason=MORE)

    def other_tab(data): data["journalPersistedTail"][0]["mutation"] = {"upsertItem": {"id": TAB4}}
    def other_kind(data): data["journalPersistedTail"][0]["mutation"] = {"deleteItem": {"id": TAB3}}
    def other_device(data): data["journalPersistedTail"][0]["deviceID"] = PROFILE
    def key_more(data): data["journalPersistedTail"][0]["note"] = 1
    for edit, what in ((other_tab, "names another tab"), (other_kind, "is another kind of change"), (other_device, "is from another device"),
                       (key_more, "has one more key")):
        case("entry-" + edit.__name__.replace("_", "-"), f"the save, and its journal entry {what}", saved(edit=edit), reason=MORE)
    case("entry-one-more", "one journal entry more in the tail", sidebar(flushed=42, tail=((43, STAMP_AFTER), (44, STAMP_AFTER))), reason=MORE)
    case("entry-one-fewer", "no journal entry left in the tail", sidebar(flushed=42, tail=()), reason=MORE)

    # The three fields themselves

    case("fell-flushed-sequence", "lastFlushedSequence fell", sidebar(flushed=40, tail=((43, STAMP_AFTER),)), reason="lastFlushedSequence fell (41 → 40)")
    case("fell-tail-sequence", "the tail entry's sequence fell", sidebar(flushed=42, tail=((41, STAMP_AFTER),)),
         reason="journalPersistedTail[0].sequence fell (42 → 41)")
    case("stamp-before-the-run", "a new entry stamped before the run began, past the slack",
         sidebar(flushed=42, tail=((43, STAMP_AFTER - 100 - SLACK - 1),)), reason="is 6.0 s before the run began")
    case("stamp-after-the-run", "a new entry stamped after the run ended, past the slack",
         sidebar(flushed=42, tail=((43, STAMP_AFTER + 200 + SLACK + 1),)), reason="is 6.0 s after the run ended")
    case("stamp-old-under-a-new-sequence", "the sequence rose and the time is the old entry's", sidebar(flushed=42, tail=((43, STAMP_BEFORE),)),
         reason="s before the run began")
    case("stamp-new-under-the-old-sequence", "the time moved and the sequence did not", sidebar(flushed=42, tail=((42, STAMP_AFTER),)),
         reason="under the same sequence (42)")
    case("same-data-other-order", "the pairs in another order and no sequence risen", sidebar(order=1), reason="no sequence rose")
    case("same-data-other-spacing", "other spacing and no sequence risen", sidebar(indent=1), reason="no sequence rose")

    def text_sequence(data): data["journalPersistedTail"][0]["sequence"] = "43"
    def text_flushed(data): data["lastFlushedSequence"] = "42"
    def true_flushed(data): data["lastFlushedSequence"] = True
    def fraction_flushed(data): data["lastFlushedSequence"] = 42.5
    def negative_flushed(data): data["lastFlushedSequence"] = -1
    def null_flushed(data): data["lastFlushedSequence"] = None
    def fraction_sequence(data): data["journalPersistedTail"][0]["sequence"] = 43.5
    def false_sequence(data): data["journalPersistedTail"][0]["sequence"] = False
    def text_stamp(data): data["journalPersistedTail"][0]["timestamp"] = "786890300.25"
    def true_stamp(data): data["journalPersistedTail"][0]["timestamp"] = True
    def null_stamp(data): data["journalPersistedTail"][0]["timestamp"] = None
    def no_stamp(data): del data["journalPersistedTail"][0]["timestamp"]
    def no_sequence(data): del data["journalPersistedTail"][0]["sequence"]
    def no_flushed(data): del data["lastFlushedSequence"]
    def no_tail(data): del data["journalPersistedTail"]
    def tail_no_list(data): data["journalPersistedTail"] = {"sequence": 43, "timestamp": STAMP_AFTER}
    def entry_no_object(data): data["journalPersistedTail"][0] = [43, STAMP_AFTER]
    flushed_why = "it has no lastFlushedSequence that is a whole number"
    entry_why = "journalPersistedTail[0] has no sequence and timestamp that are numbers"
    tail_why = "it has no journalPersistedTail list"
    not_numbers = ((text_sequence, entry_why), (text_flushed, flushed_why), (true_flushed, flushed_why), (fraction_flushed, flushed_why),
                   (negative_flushed, flushed_why), (null_flushed, flushed_why), (fraction_sequence, entry_why), (false_sequence, entry_why),
                   (text_stamp, entry_why), (true_stamp, entry_why), (null_stamp, entry_why), (no_stamp, entry_why), (no_sequence, entry_why),
                   (no_flushed, flushed_why), (no_tail, tail_why), (tail_no_list, tail_why), (entry_no_object, entry_why))
    for edit, why in not_numbers:
        name = edit.__name__.replace("_", "-")
        case("field-" + name, f"one of the three fields is no number at the last look ({name})", saved(edit=edit), reason=last(why))
    for edit, why in (not_numbers[0], not_numbers[2], not_numbers[14]):
        name = edit.__name__.replace("_", "-")
        case("field-" + name + "-at-first", f"the same at the first look: a file that was not right before is not made right by the save ({name})",
             saved(), before=sidebar(edit=edit), reason=first(why))
    for name, old, new, why in (
            ("field-flushed-with-an-exponent", '"lastFlushedSequence": 42', '"lastFlushedSequence": 4.2e1', flushed_why),
            ("field-flushed-as-42-point-0", '"lastFlushedSequence": 42', '"lastFlushedSequence": 42.0', flushed_why),
            ("field-flushed-minus-zero", '"lastFlushedSequence": 42', '"lastFlushedSequence": -0', flushed_why),
            ("field-flushed-past-64-bits", '"lastFlushedSequence": 42', '"lastFlushedSequence": 18446744073709551616', flushed_why),
            ("field-sequence-past-64-bits", '"sequence": 43', '"sequence": 99999999999999999999999', entry_why),
            ("field-stamp-past-a-double", '"timestamp": 786890300.25', '"timestamp": 1e999', entry_why)):
        case(name, "one of the three fields is a number, and not one the rule takes", swapped(old, new)(saved()), reason=last(why))
    case("field-flushed-at-64-bits", "the largest sequence 64 bits hold, at both looks, and the tail's risen",
         swapped('"lastFlushedSequence": 42', '"lastFlushedSequence": 18446744073709551615')(saved()),
         before=swapped('"lastFlushedSequence": 41', '"lastFlushedSequence": 18446744073709551615')(sidebar()),
         fields=f"journalPersistedTail[0].sequence 42 → 43, journalPersistedTail[0].timestamp {STAMP_BEFORE!r} → {STAMP_AFTER!r}")

    # A named dictionary that is no list of pairs

    def odd(data): data["tabsByID"].append(TAB1)
    def key_twice(data): data["tabsByID"] += [TAB1, {}]
    def object_instead(data): data["foldersByID"] = {}
    def key_no_text(data): data["splitsByID"][0] = 7
    for edit, name, why in ((odd, "tabsByID", "is no list of keys and values"), (key_twice, "tabsByID", "is no list of keys and values, each key once"),
                            (object_instead, "foldersByID", "is no list of keys and values"), (key_no_text, "splitsByID", "is no list of keys and values, each key once")):
        case("dictionary-" + edit.__name__.replace("_", "-"), f"{name} is not a dictionary written as a flat list", saved(edit=edit),
             reason=last(f"{name} {why}"))

    # Not JSON

    good = saved()
    version_line = b'"schemaVersion": 10'
    assert good.count(version_line) == 1
    for name, what, data, why in (
            ("notjson-cut-short", "the file's last byte is missing", good[:-1], NOT_JSON),
            ("notjson-text-after", "a letter after the closing brace", good + b"x", NOT_JSON),
            ("notjson-two-values", "a second value after the first", good + b" {}", NOT_JSON),
            ("notjson-empty", "an empty file", b"", NOT_JSON),
            ("notjson-only-spaces", "a file of spaces", b"  \n", NOT_JSON),
            ("notjson-a-list", "a list, not an object", b"[]", "its JSON is not an object"),
            ("notjson-a-number", "a number, not an object", b"7", "its JSON is not an object"),
            ("notjson-a-string", "a string, not an object", b'"text"', "its JSON is not an object"),
            ("notjson-nan", "NaN where a number was", good.replace(version_line, b'"schemaVersion": NaN'), NOT_JSON),
            ("notjson-infinity", "-Infinity where a number was", good.replace(version_line, b'"schemaVersion": -Infinity'), NOT_JSON),
            ("notjson-byte-order-mark", "a UTF-8 byte-order mark before the file", b"\xef\xbb\xbf" + good, NOT_JSON),
            ("notjson-utf-16", "the file in UTF-16 with its mark", good.decode().encode("utf-16"), NOT_JSON),
            ("notjson-utf-16-no-mark", "the file in UTF-16 with no mark", good.decode().encode("utf-16-le"), NOT_JSON),
            ("notjson-comma-before-brace", "a comma before a closing brace", good[:-2] + b",\n}", NOT_JSON),
            ("notjson-comma-before-bracket", "a comma before a closing bracket", good.replace(b'"entries": []', b'"entries": [1,]'), NOT_JSON),
            ("notjson-raw-control-character", "a raw control character inside a string", good.replace(b'"Two"', b'"T\x01wo"'), NOT_JSON),
            ("notjson-raw-tab-in-text", "a raw tab inside a string", good.replace(b'"Two"', b'"T\two"'), NOT_JSON),
            ("notjson-bad-escape", "an escape JSON does not have", good.replace(b'"Two"', b'"T\\xwo"'), NOT_JSON),
            ("notjson-short-escape", "a \\u escape of three digits", good.replace(b'"Two"', b'"T\\u12 wo"'), NOT_JSON),
            ("notjson-stray-byte", "a byte that is no UTF-8", good.replace(b'"Two"', b'"T\xffwo"'), NOT_JSON),
            ("notjson-longer-form-utf-8", "a slash in UTF-8's two-byte form", good.replace(b'"Two"', b'"T\xc0\xafwo"'), NOT_JSON),
            ("notjson-utf-8-half-pair", "half of a UTF-16 pair as UTF-8 bytes", good.replace(b'"Two"', b'"T\xed\xa0\x80wo"'), NOT_JSON),
            ("notjson-cut-utf-8", "a UTF-8 sequence cut short", good.replace(b'"Two"', b'"T\xe2\x82wo"'), NOT_JSON),
            ("notjson-leading-zero", "a number with a leading zero", good.replace(version_line, b'"schemaVersion": 010'), NOT_JSON),
            ("notjson-plus-sign", "a number with a plus sign", good.replace(version_line, b'"schemaVersion": +10'), NOT_JSON),
            ("notjson-dot-with-no-digit", "a number that ends in a dot", good.replace(version_line, b'"schemaVersion": 10.'), NOT_JSON),
            ("notjson-hex-number", "a number in hex", good.replace(version_line, b'"schemaVersion": 0x10'), NOT_JSON),
            ("notjson-single-quotes", "a key in single quotes", good.replace(b'"schemaVersion"', b"'schemaVersion'"), NOT_JSON),
            ("notjson-comment", "a comment after the file", good + b"// saved", NOT_JSON),
            ("notjson-other-space", "a no-break space between tokens", good + b"\xc2\xa0", NOT_JSON),
            ("notjson-form-feed", "a form feed between tokens", good.replace(version_line, b'"schemaVersion":\x0c10'), NOT_JSON),
            ("notjson-capital-true", "True with a capital", good.replace(version_line, b'"schemaVersion": True'), NOT_JSON),
            ("notjson-key-with-no-value", "a key with no value", good.replace(version_line, b'"schemaVersion":'), NOT_JSON),
            ("notjson-key-no-string", "a key that is a number", good.replace(b'"schemaVersion"', b"10"), NOT_JSON),
            ("notjson-nested-600-deep", "a value 600 lists deep", saved(edit=deep(600), indent=None), NOT_JSON),
            ("notjson-nested-past-the-limit", "a value whose innermost list is the 513th thing inside another", saved(edit=deep(512), indent=None), NOT_JSON),
            ("notunicode-half-pair-escape", "an escaped first half of a UTF-16 pair with no second", good.replace(b'"Two"', b'"T\\ud83dwo"'),
             "it holds text that is not Unicode"),
            ("notunicode-second-half-escape", "an escaped second half of a UTF-16 pair alone", good.replace(b'"Two"', b'"T\\ude00wo"'),
             "it holds text that is not Unicode"),
            ("notunicode-half-pair-in-a-key", "an escaped half pair in a key", good.replace(b'"schemaVersion"', b'"schema\\ud800Version"'),
             "it holds text that is not Unicode"),
            ("twice-at-the-top", "a key twice in the file's object", good.replace(version_line, b'"schemaVersion": 10,\n  "schemaVersion": 10'), KEY_TWICE),
            ("twice-in-a-tab", "a key twice in one tab", good.replace(b'"title": "Two"', b'"title": "Two", "title": "Two"'), KEY_TWICE),
            ("twice-with-an-escape", "a key twice, once written with an escape", good.replace(b'"title": "Two"', b'"title": "Two", "\\u0074itle": "Two"'), KEY_TWICE),
            ("twice-in-the-journal-entry", "the entry's sequence twice", good.replace(b'"sequence": 43', b'"sequence": 43, "sequence": 43'), KEY_TWICE),
            ("twice-the-flushed-sequence", "lastFlushedSequence twice, the second as before the save",
             good.replace(b'"lastFlushedSequence": 42', b'"lastFlushedSequence": 42,\n  "lastFlushedSequence": 41'), KEY_TWICE)):
        assert data != good, name
        case(name, f"at the last look, {what}", data, reason=last(why))
    for name, what, data, why in (
            ("notjson-cut-short-at-first", "the file's last byte is missing", sidebar()[:-1], NOT_JSON),
            ("notjson-byte-order-mark-at-first", "a UTF-8 byte-order mark before the file", b"\xef\xbb\xbf" + sidebar(), NOT_JSON),
            ("notjson-comma-before-brace-at-first", "a comma before the closing brace", sidebar()[:-2] + b",\n}", NOT_JSON),
            ("twice-in-a-tab-at-first", "a key twice in one tab", sidebar().replace(b'"title": "Two"', b'"title": "Two", "title": "Two"'), KEY_TWICE)):
        case(name, f"at the first look, {what}: the save does not make it right", saved(), before=data, reason=first(why))
    return found


def write(root):
    """The case folders under `root`, and nothing else there but this script."""
    root = Path(root)
    root.mkdir(parents=True, exist_ok=True)
    wanted = cases()
    names = {name for name, _, _, _ in wanted}
    for old in root.iterdir():
        if old.is_dir() and old.name not in names:
            shutil.rmtree(old)
    for name, before, after, case in wanted:
        folder = root / name
        folder.mkdir(exist_ok=True)
        (folder / "before.json").write_bytes(before)
        (folder / "after.json").write_bytes(after)
        (folder / "case.json").write_text(json.dumps(case, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")
    return len(wanted)


def main(argv):
    if argv[1:] == ["--list"]:
        for name, _, _, case in cases():
            print(f"{name}: {case['verdict']}: {case['what']}")
        return 0
    if argv[1:]:
        print(__doc__, file=sys.stderr)
        return 64
    print(f"{write(HERE)} cases written to {HERE}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
