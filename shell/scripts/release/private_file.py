"""A file only its owner can read, for what a watch keeps between its two looks.

`owner-data-watch.py` keeps the digests of the person's files, `prompt-window-watch.py` the
titles of prompt windows. Both write their first look through `write_private`, so the rule is
in one place (security QD-01; consistency REVIEW-eae75a852-4dbef5db2, should 1).

Loaded by path: the watches run under `python3 -I`, which keeps their folder off sys.path.
"""
import os


def write_private(path, text):
    """A new file its owner alone can read; an older one of that name is replaced.

    The old name is removed first and the file is then made new (`O_EXCL`), so it never keeps an
    older file's mode, and a link at that name is removed, never followed (`O_NOFOLLOW`)."""
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
        handle.write(text)
