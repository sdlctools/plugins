#!/usr/bin/env python3
"""Every use of jq's raw input (-R) in shell scripts, for check-person-text.sh.

    raw_input.py FILE…    a line per use that says no reason: FILE:LINE: the line; exit 1 when there is one

jq -R damages a letter of more than one byte that falls across 4,095 bytes of a line (_jst_text.sh), so a person's text
never goes through it. A use that reads something else says so in its place: a comment, on the use's own line or right
above its command, "raw input: <why it is safe>".

A use is found by reading the command as the shell does: from the word jq, quoted or not, to the command's end (a pipe,
; & ) or a new line that isn't inside quotes), wherever the option stands: after a program of several lines, a
redirection (2>&1), a <( ) or a `command` too, and quoted in any way ('-R', $'-R'). What it can't see: an option that
comes from a variable or is put together from pieces the shell only joins as it runs, and jq under another name (a
variable, an alias, a function). A comment after a command that spells a use out is found as one: say it in other words.
"""

import re
import sys

JQ = re.compile(r"""(?<![\w.$/-])(?:[\w.~/-]*/)?jq(?=[\s\\<>"'])""")
RAW = re.compile(r"-[A-Za-z]*R[A-Za-z]*|--raw-input")
REASON = re.compile(r"#.*\braw input: \S")


def substitution(text, i):
    """The end of the ``$( … )`` whose text starts at ``i``."""
    while i < len(text) and text[i] != ")":
        i = quoted(text, i)[1] if text[i] in "'\"\\" else substitution(text, i + 1) if text[i] == "(" else i + 1
    return i + 1


def quoted(text, i):
    """``(what it holds, its end)`` of the quoted piece or the escaped character at ``i``."""
    if text[i] == "\\":
        return ("" if text[i + 1:i + 2] == "\n" else text[i + 1:i + 2]), i + 2
    if text[i] == "'":
        end = text.find("'", i + 1)
        end = len(text) if end < 0 else end
        return text[i + 1:end], end + 1
    start = i = i + 1
    while i < len(text) and text[i] != '"':
        i = i + 2 if text[i] == "\\" else substitution(text, i + 2) if text.startswith("$(", i) else i + 1
    return text[start:i], i + 1


def ansi(text, i):
    """``(what it holds, its end)`` of the ``$'…'`` whose first quote is at ``i``: its escapes read as the shell does."""
    end = i + 1
    while end < len(text) and text[end] != "'":
        end += 2 if text[end] == "\\" else 1
    piece = text[i + 1:end]
    try:
        piece = piece.encode("latin-1", "backslashreplace").decode("unicode_escape")
    except UnicodeDecodeError:
        pass
    return piece, end + 1


def in_backquotes(text, i):
    """Whether ``i`` is inside a `command` that began on its line: the next backquote then ends it, else it begins one."""
    return len(re.findall(r"(?<!\\)`", text[text.rfind("\n", 0, i) + 1:i])) % 2 == 1


def words(text, i):
    """``(word, where it starts)`` of the command that goes on at ``i``, right after its name."""
    inside, word, start = in_backquotes(text, i), "", None
    if text[i:i + 1] in ("'", '"'):  # the name was quoted
        i += 1
    while i < len(text):
        c, before, after = text[i], text[i - 1], text[i + 1:i + 2]
        if c in " \t" or text.startswith("\\\n", i):
            if start is not None:
                yield word, start
            word, start = "", None
            i += 1 if c in " \t" else 2
            continue
        redirects = (c == "&" and (before in "<>" or after == ">")) or (c == "|" and before == ">")  # 2>&1, &>f, >|f
        if (c in "\n|;&)" and not redirects) or (c == "`" and inside) or (c == "#" and start is None):
            break
        start = i if start is None else start
        if c == "`":
            end = re.compile(r"(?<!\\)`").search(text, i + 1)
            i = end.end() if end else len(text)
        elif c == "(" and before in "<>":
            i = substitution(text, i + 1)
        elif c == "$" and after == "'":
            piece, i = ansi(text, i + 1)
            word += piece
        elif c in "'\"\\":
            piece, i = quoted(text, i)
            word += piece
        elif text.startswith("$(", i):
            i = substitution(text, i + 2)
        else:
            word += c
            i += 1
    if start is not None:
        yield word, start


def says_why(lines, at, command):
    """Whether line ``at`` (the option's) or the comments right above ``command``'s first line give the reason."""
    if REASON.search(lines[at]):
        return True
    while command > 0 and lines[command - 1].endswith("\\"):
        command -= 1
    while command > 0 and lines[command - 1].lstrip().startswith("#"):
        command -= 1
        if REASON.search(lines[command]):
            return True
    return False


def uses(text):
    lines, seen = text.split("\n"), set()
    for found in JQ.finditer(text):
        first = text.count("\n", 0, found.start())
        if lines[first].lstrip().startswith("#"):
            continue
        for word, start in words(text, found.end()):
            at = text.count("\n", 0, start)
            if RAW.fullmatch(word) and at not in seen and not says_why(lines, at, first):
                seen.add(at)
                yield at + 1, lines[at].strip()


def main(files):
    bad = 0
    for name in files:
        with open(name, encoding="utf-8", errors="replace") as f:
            for line, text in uses(f.read()):
                bad += 1
                print(f"{name}:{line}: {text[:160]}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
